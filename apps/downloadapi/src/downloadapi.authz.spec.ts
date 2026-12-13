import { INestApplication, Logger, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as cookieParser from 'cookie-parser';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { CASE_ACCESS_SQL } from 'apps/download/src/auth/download-access';
import { JOB_ACCESS_SQL, JOB_CASE_SQL } from './auth/job-access';
import { DownloadapiModule } from './downloadapi.module';
import { DownloadapiService } from './downloadapi.service';
import { S3FileService } from './services/s3-file.service';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { CASE_KEY_SQL } from '@app/global/utility/module-permission/case-keys';
import { EXP, EXP_DENIED } from '@app/global/utility/module-permission/exports-keys';

// A real Nest HTTP app built from DownloadapiModule's own controller list and configure() (the
// JwtMiddleware wiring), with main.ts's global ValidationPipe. The database, Redis, config and the
// job services are stand-ins, so what is tested is who may start a package of a case, who may get
// a package's download URL, and who may start, stop, retry or delete a package by its id.

const SECRET = 'downloadapi-authz-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111'; // team member of CASE_A
const ADMIN = '22222222-2222-4222-8222-222222222222'; // global admin, on no team
const COLLEAGUE = '44444444-4444-4444-8444-444444444444'; // team member of CASE_A who holds none of its packages
const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const SEC_A = 'a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5';
const SEC_B = 'b5b5b5b5-b5b5-4b5b-8b5b-b5b5b5b5b5b5';
const JOB_A = 'c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'; // a package of CASE_A
const JOB_B = 'c0c0b0b0-b0b0-4b0b-8b0b-b0b0b0b0b0b0'; // a package of CASE_B

const BROWSERS: Record<string, { id: string; a: boolean }> = {
    [MEMBER]: { id: 'browser-member', a: false },
    [ADMIN]: { id: 'browser-admin', a: true },
    [COLLEAGUE]: { id: 'browser-colleague', a: false },
};
const sections: Record<string, string> = { [SEC_A]: CASE_A, [SEC_B]: CASE_B };
const jobs: Record<string, string> = { [JOB_A]: CASE_A, [JOB_B]: CASE_B };
const isAdmin = (u: string) => u === ADMIN;
const member = (u: string, c: string) => (u === MEMBER || u === COLLEAGUE) && c === CASE_A;
// Who holds each package (download."Users"; owner D8 (a): package actions follow the holder rule), and what was stored.
const holders: Record<string, string[]> = { [JOB_A]: [MEMBER], [JOB_B]: [] };
const stored: Record<string, { isHyperlink: boolean; jInclude: unknown }> = {
    [JOB_A]: { isHyperlink: false, jInclude: { includes: ['evidence', 'annotate'], sections: ['A'] } },
    [JOB_B]: { isHyperlink: true, jInclude: null },
};
// Exports and outputs keys (card 9), as et_my_case_allows answers them: on unless listed (`${user}|${case}|${key}`).
const keysOff = new Set<string>();
const keyDown = { on: false };
const row = (bAllowed: boolean, extra: Record<string, unknown> = {}) => ({ success: true, data: [{ bAllowed, ...extra }] });

// Export / Download (ED) per user and case, as et_pm_get_user_permission answers it (null jPermission = global admin).
const edDenied = new Set<string>(); // `${user}|${case}`
const edSwitch = { on: false };
const executeRef = jest.fn(async (fn: string, p: any) => (fn === 'pm_get_user_permission'
    ? { success: true, data: [[{ msg: 1, jPermission: isAdmin(p.nMasterid) ? null : (edDenied.has(`${p.nMasterid}|${p.nCaseid}`) ? ['ED'] : null),
        jEnforced: edSwitch.on ? ['ED'] : [] }]] }
    : { success: true, data: [] }));

const rowQuery = jest.fn(async (sql: string, p: any[]) => {
    if (sql === CASE_ACCESS_SQL) {
        const [u, c, s] = p;
        return row([CASE_A, CASE_B].includes(c) && (s === null || sections[s] === c) && (isAdmin(u) || member(u, c)));
    }
    if (sql === JOB_ACCESS_SQL) {
        const [u, j] = p;
        return row(isAdmin(u) || (j in jobs && member(u, jobs[j]) && holders[j].includes(u)),
            { bAdmin: isAdmin(u), nCaseid: jobs[j] ?? null, isHyperlink: stored[j]?.isHyperlink ?? null, jInclude: stored[j]?.jInclude ?? null });
    }
    if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: member(p[1], p[0]) }] };
    if (sql === CASE_KEY_SQL) {
        const [c, u, k] = p;
        if (keyDown.on) return { success: false, error: 'db down' };
        return { success: true, data: [{ ok: isAdmin(u) || !keysOff.has(`${u}|${c}|${k}`) }] };
    }
    // the access limit's look-up of a job's case (only asked while CASE_ACCESS_ENFORCE is on)
    if (sql === JOB_CASE_SQL) return { success: true, data: p[0] in jobs ? [{ nCaseid: jobs[p[0]] }] : [] };
    return { success: false, error: 'unexpected SQL' };
});
const db = { rowQuery, executeRef };
const gate = { check: jest.fn(async (..._args: unknown[]): Promise<any> => ({ kind: 'pass' })) };
const rds = {
    getValue: jest.fn(withActiveAccountCache(async (key: string) => JSON.stringify(BROWSERS[key.replace('user/', '')] ?? null))),
    deleteValue: jest.fn(),
};
const jobsService = {
    insertDownloadJob: jest.fn(async (body: any) => ({ msg: 1, nDPid: JOB_A, by: body.nMasterid })),
    getDownloadUrl: jest.fn(async () => ({ cUrl: 'https://spaces.example/package.zip?sig=x' })),
    startDownloadJob: jest.fn(async (body: any) => ({ msg: 1, value: 'started', by: body.nMasterid })),
    stopAndRemoveJob: jest.fn(async (body: any) => ({ msg: 1, by: body.nMasterid })),
    retryFailedJob: jest.fn(async (body: any) => ({ msg: 1, value: 'retried', by: body.nMasterid })),
    deleteJob: jest.fn(async (body: any) => ({ msg: 1, value: 'Deleted!', by: body.nMasterid })),
    getDownloadJobs: jest.fn(async () => []),
};
/** The job-id routes: path, the service method behind it, and the body field naming the package. */
const JOB_ROUTES = [
    ['/startjob', 'startDownloadJob', 'jobId'],
    ['/deletejob', 'stopAndRemoveJob', 'nDPid'],
    ['/retryjob', 'retryFailedJob', 'nDPid'],
    ['/delete', 'deleteJob', 'nDPid'],
] as const;
const jobCalls = () => JOB_ROUTES.reduce((n, [, fn]) => n + jobsService[fn].mock.calls.length, 0);
const s3Files = {
    isRewriteConfigured: jest.fn(() => false),
    insertDownloadJob: jest.fn(async (body: any) => ({ msg: 1, nDPid: JOB_A, by: body.nMasterid })),
};

@Module({
    controllers: Reflect.getMetadata('controllers', DownloadapiModule),
    providers: [
        { provide: DownloadapiService, useValue: jobsService },
        { provide: S3FileService, useValue: s3Files },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: gate },
        { provide: RedisDbService, useValue: rds },
        { provide: ConfigService, useValue: { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : undefined) } },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (DownloadapiModule.prototype as any).configure.call(this, consumer);
    }
}

const bearer = (userId: string) => ({ Authorization: `Bearer ${jwt.sign({ userId, broweserId: BROWSERS[userId].id }, SECRET)}` });
const pick = (nCaseid: string, nSectionid?: string, extra: Record<string, unknown> = {}) => ({
    nCaseid, ...(nSectionid === undefined ? {} : { nSectionid }), jFolders: '[]', jFiles: '[]', isHyperlink: false, ...extra,
});

describe('downloadapi: packages and their URLs need a member of the case', () => {
    let app: INestApplication;
    const http = () => request(app.getHttpServer());
    const started = () => jobsService.insertDownloadJob.mock.calls.length + s3Files.insertDownloadJob.mock.calls.length;

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined); // JwtMiddleware logs every request
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.use(cookieParser());
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        await app.init();
    });

    afterAll(async () => {
        await app?.close();
        jest.restoreAllMocks();
    });

    beforeEach(() => jest.clearAllMocks());

    it("refuses to package another case, or a section of another case, even for a member of the case named", async () => {
        for (const route of ['/startdownload', '/startdownloadhyperlink']) {
            for (const body of [pick(CASE_B, SEC_B), pick(CASE_B), pick(CASE_A, SEC_B), pick(CASE_B, SEC_A)]) {
                const res = await http().post(route).set(bearer(MEMBER)).send(body);
                expect({ route, body, status: res.status }).toEqual({ route, body, status: 403 });
            }
        }
        expect(started()).toBe(0);
    });

    it('packages a member\'s own case (with its section, or none), and any case for a global admin', async () => {
        for (const route of ['/startdownload', '/startdownloadhyperlink']) {
            for (const [user, body] of [[MEMBER, pick(CASE_A, SEC_A)], [MEMBER, pick(CASE_A, '')], [MEMBER, pick(CASE_A)],
                [ADMIN, pick(CASE_B, SEC_B)]] as const) {
                const res = await http().post(route).set(bearer(user)).send(body);
                expect({ route, user, status: res.status }).toEqual({ route, user, status: 201 });
                expect(res.body.by).toBe(user); // the token user, not a body nMasterid
            }
        }
        expect(started()).toBe(8);
    });

    it("refuses a URL for another case's package, or an unknown one, and mints none", async () => {
        for (const nDPid of [JOB_B, 'deadbeef-dead-4bee-8eef-deadbeefdead', '']) {
            const res = await http().get('/get/url').query({ nDPid }).set(bearer(MEMBER));
            expect({ nDPid, status: res.status }).toEqual({ nDPid, status: 403 });
        }
        expect((await http().get('/get/url').query({ nDPid: 'not-a-uuid' }).set(bearer(MEMBER))).status).toBe(400); // DTO
        expect(jobsService.getDownloadUrl).not.toHaveBeenCalled();
    });

    it("gives a member the URL of their case's package, and a global admin any", async () => {
        expect((await http().get('/get/url').query({ nDPid: JOB_A }).set(bearer(MEMBER))).status).toBe(200);
        expect((await http().get('/get/url').query({ nDPid: JOB_B }).set(bearer(ADMIN))).status).toBe(200);
        expect(jobsService.getDownloadUrl).toHaveBeenCalledTimes(2);
    });

    it('answers 500 and mints nothing when the access lookup fails', async () => {
        rowQuery.mockResolvedValueOnce({ success: false, error: 'db down' } as any);
        expect((await http().get('/get/url').query({ nDPid: JOB_A }).set(bearer(MEMBER))).status).toBe(500);
        expect(jobsService.getDownloadUrl).not.toHaveBeenCalled();
    });

    it("refuses to start, stop, retry or delete another case's package, or an unknown one, and touches none", async () => {
        for (const [route, , field] of JOB_ROUTES) {
            for (const id of [JOB_B, 'deadbeef-dead-4bee-8eef-deadbeefdead', '']) {
                const res = await http().post(route).set(bearer(MEMBER)).send({ [field]: id });
                expect({ route, id, status: res.status }).toEqual({ route, id, status: 403 });
            }
            expect((await http().post(route).set(bearer(MEMBER)).send({ [field]: 'not-a-uuid' })).status).toBe(400); // DTO
        }
        expect(rowQuery).toHaveBeenCalledWith(JOB_ACCESS_SQL, [MEMBER, JOB_B]);
        expect(jobCalls()).toBe(0);
    });

    it("lets a member start, stop, retry and delete their case's package, and a global admin any, as the token user", async () => {
        for (const [route, fn, field] of JOB_ROUTES) {
            for (const [user, id] of [[MEMBER, JOB_A], [ADMIN, JOB_B]] as const) {
                const res = await http().post(route).set(bearer(user)).send({ [field]: id, nMasterid: MEMBER });
                expect({ route, user, status: res.status }).toEqual({ route, user, status: 201 });
                expect(res.body.by).toBe(user); // JwtMiddleware's user, not the body's nMasterid
                expect(rowQuery).toHaveBeenCalledWith(JOB_ACCESS_SQL, [user, id]); // then the card's key reads
            }
            expect(jobsService[fn]).toHaveBeenCalledTimes(2);
        }
    });

    it('answers 500 and touches no package when the access lookup of a job-id route fails', async () => {
        for (const [route, , field] of JOB_ROUTES) {
            rowQuery.mockResolvedValueOnce({ success: false, error: 'db down' } as any);
            expect((await http().post(route).set(bearer(MEMBER)).send({ [field]: JOB_A })).status).toBe(500);
        }
        expect(jobCalls()).toBe(0);
    });

    describe('Export / Download (ED): denied and switched on, packages and their URLs are refused', () => {
        const ED_TEXT = 'You do not have permission to export or download from this case.';
        /** The export routes: start a package (body case), or act on one by id (its case). */
        const ED_CALLS: Array<[string, () => request.Test]> = [
            ['POST /startdownload', () => http().post('/startdownload').set(bearer(MEMBER)).send(pick(CASE_A, SEC_A))],
            ['POST /startdownloadhyperlink', () => http().post('/startdownloadhyperlink').set(bearer(MEMBER)).send(pick(CASE_A, SEC_A))],
            ['GET /get/url', () => http().get('/get/url').query({ nDPid: JOB_A }).set(bearer(MEMBER))],
            ['POST /startjob', () => http().post('/startjob').set(bearer(MEMBER)).send({ jobId: JOB_A })],
            ['POST /retryjob', () => http().post('/retryjob').set(bearer(MEMBER)).send({ nDPid: JOB_A })],
        ];
        const work = () => started() + jobsService.getDownloadUrl.mock.calls.length
            + jobsService.startDownloadJob.mock.calls.length + jobsService.retryFailedJob.mock.calls.length;

        afterEach(() => {
            edDenied.clear();
            edSwitch.on = false;
        });

        it('refuses MEMBER with 403 and the owner sentence on every export route, and starts no work', async () => {
            edDenied.add(`${MEMBER}|${CASE_A}`);
            edSwitch.on = true;
            for (const [name, call] of ED_CALLS) {
                const res = await call();
                expect({ name, status: res.status }).toEqual({ name, status: 403 });
                expect(JSON.stringify(res.body)).toContain(ED_TEXT);
            }
            expect(work()).toBe(0);
            expect(executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE_A, nMasterid: MEMBER });
        });

        it('still lets MEMBER stop and delete their package (not an export)', async () => {
            edDenied.add(`${MEMBER}|${CASE_A}`);
            edSwitch.on = true;
            expect((await http().post('/deletejob').set(bearer(MEMBER)).send({ nDPid: JOB_A })).status).toBe(201);
            expect((await http().post('/delete').set(bearer(MEMBER)).send({ nDPid: JOB_A })).status).toBe(201);
            expect(executeRef).not.toHaveBeenCalled();
        });

        it('works exactly as today with the switch off, or with ED not denied', async () => {
            edDenied.add(`${MEMBER}|${CASE_A}`);
            for (const [name, call] of ED_CALLS) expect({ name, ok: (await call()).status < 300 }).toEqual({ name, ok: true });
            edDenied.clear();
            edSwitch.on = true;
            for (const [name, call] of ED_CALLS) expect({ name, ok: (await call()).status < 300 }).toEqual({ name, ok: true });
            expect(work()).toBe(2 * ED_CALLS.length);
        });

        it('never refuses a global admin', async () => {
            edSwitch.on = true;
            expect((await http().post('/startdownload').set(bearer(ADMIN)).send(pick(CASE_B, SEC_B))).status).toBe(201);
            expect((await http().get('/get/url').query({ nDPid: JOB_B }).set(bearer(ADMIN))).status).toBe(200);
        });

        it("gives a non-member today's answer, without reading the permission", async () => {
            edDenied.add(`${MEMBER}|${CASE_B}`);
            edSwitch.on = true;
            const res = await http().get('/get/url').query({ nDPid: JOB_B }).set(bearer(MEMBER));
            expect(res.status).toBe(403);
            expect(JSON.stringify(res.body)).toContain('You are not permitted to download this package');
            expect((await http().post('/startdownload').set(bearer(MEMBER)).send(pick(CASE_B, SEC_B))).status).toBe(403);
            expect(executeRef).not.toHaveBeenCalled();
            expect(work()).toBe(0);
        });

        it('order: an ended member who is also ED-denied gets the "access ended" answer on the job routes, not the ED 403', async () => {
            const saved = process.env.CASE_ACCESS_ENFORCE;
            process.env.CASE_ACCESS_ENFORCE = 'true';
            gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE_A }));
            edDenied.add(`${MEMBER}|${CASE_A}`);
            edSwitch.on = true;
            try {
                for (const [name, call] of ED_CALLS.filter(([n]) => !n.includes('startdownload'))) {
                    const res = await call();
                    expect({ name, status: res.status }).toEqual({ name, status: 403 });
                    expect({ name, body: res.body }).toMatchObject({ name, body: { cCode: 'case_access_ended', nCaseid: CASE_A } });
                }
                expect(executeRef).not.toHaveBeenCalled();
                expect(work()).toBe(0);
            } finally {
                gate.check.mockImplementation(async () => ({ kind: 'pass' }));
                if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
            }
        });

        it('fails closed (503) when the job gate answers a member with no case and no admin flag', async () => {
            edSwitch.on = true;
            rowQuery.mockResolvedValueOnce({ success: true, data: [{ bAllowed: true, bAdmin: false, nCaseid: null }] } as any);
            expect((await http().get('/get/url').query({ nDPid: JOB_A }).set(bearer(MEMBER))).status).toBe(503);
            expect(jobsService.getDownloadUrl).not.toHaveBeenCalled();
        });

        it('reads nothing for a global admin flagged by the job gate', async () => {
            edSwitch.on = true;
            expect((await http().get('/get/url').query({ nDPid: 'deadbeef-dead-4bee-8eef-deadbeefdead' }).set(bearer(ADMIN))).status).toBe(200);
            expect(executeRef).not.toHaveBeenCalled();
        });
        it('refuses with 503 and starts no work when the permission read fails', async () => {
            for (const [name, call] of ED_CALLS) {
                executeRef.mockResolvedValueOnce({ success: false, error: 'db down' } as any);
                const res = await call();
                expect({ name, status: res.status }).toEqual({ name, status: 503 });
            }
            expect(work()).toBe(0);
        });
    });
    describe('Exports and outputs card (card 9): the holder rule (D8) and the keys', () => {
        const off = (user: string, c: string, key: string) => keysOff.add(`${user}|${c}|${key}`);
        const refusedWith = (res: request.Response, key: string, what: string) => {
            expect({ what, status: res.status }).toEqual({ what, status: 403 });
            const sentence = EXP_DENIED[key as keyof typeof EXP_DENIED];
            expect({ what, body: res.body }).toEqual({ what, body: { msg: -1, value: sentence, message: sentence, cCode: 'permission_denied', cKey: key } });
        };
        const inc = (...includes: string[]) => ({ jInclude: JSON.stringify({ includes: ['evidence', ...includes], sections: ['A'] }) });
        const prepare = (extra: Record<string, unknown> = {}, route = '/startdownload') =>
            http().post(route).set(bearer(MEMBER)).send(pick(CASE_A, SEC_A, extra));
        const work = () => started() + jobCalls() + jobsService.getDownloadUrl.mock.calls.length + jobsService.getDownloadJobs.mock.calls.length;

        afterEach(() => {
            keysOff.clear();
            keyDown.on = false;
            edDenied.clear();
            edSwitch.on = false;
        });

        it('the package gate reads the holder table (download."Users"), not only the case', () => {
            expect(JOB_ACCESS_SQL).toContain('download."Users"');
        });

        it('D8 (X3): a member of the case who does not hold the package gets no URL and cannot start, stop, retry or delete it', async () => {
            expect((await http().get('/get/url').query({ nDPid: JOB_A }).set(bearer(COLLEAGUE))).status).toBe(403);
            for (const [route, , field] of JOB_ROUTES) {
                const res = await http().post(route).set(bearer(COLLEAGUE)).send({ [field]: JOB_A });
                expect({ route, status: res.status }).toEqual({ route, status: 403 });
            }
            expect(work()).toBe(0);
        });

        it('startdownload asks Prepare a case package, or Export a linked bundle when isHyperlink; nothing is queued when off', async () => {
            off(MEMBER, CASE_A, EXP.PREPARE);
            refusedWith(await prepare(), EXP.PREPARE, 'plain');
            expect((await prepare({ isHyperlink: true })).status).toBe(201);
            keysOff.clear();
            off(MEMBER, CASE_A, EXP.LINKED_BUNDLE);
            refusedWith(await prepare({ isHyperlink: true }), EXP.LINKED_BUNDLE, 'startdownload isHyperlink');
            refusedWith(await prepare({}, '/startdownloadhyperlink'), EXP.LINKED_BUNDLE, 'startdownloadhyperlink');
            expect((await prepare()).status).toBe(201);
            expect(started()).toBe(2);
        });

        it('each package include also needs its data key (D4): annotate burn marks, facts / doclinks facts, tags tags', async () => {
            off(MEMBER, CASE_A, EXP.BURN_MARKS);
            refusedWith(await prepare(inc('annotate')), EXP.BURN_MARKS, 'annotate');
            refusedWith(await prepare({ isHyperlink: true, ...inc('annotate') }), EXP.BURN_MARKS, 'annotate linked');
            expect((await prepare(inc('facts'))).status).toBe(201);
            keysOff.clear();
            off(MEMBER, CASE_A, EXP.FACTS);
            refusedWith(await prepare(inc('facts')), EXP.FACTS, 'facts');
            refusedWith(await prepare(inc('doclinks')), EXP.FACTS, 'doclinks');
            keysOff.clear();
            off(MEMBER, CASE_A, EXP.TAGS_TASKS);
            refusedWith(await prepare(inc('tags')), EXP.TAGS_TASKS, 'tags');
            expect((await prepare(inc('transcripts', 'meta'))).status).toBe(201);
            expect(started()).toBe(2);
        });

        it('includes that are not JSON are refused (400) and nothing is queued', async () => {
            expect((await prepare({ jInclude: '{"includes":["annotate"]' })).status).toBe(400);
            expect(started()).toBe(0);
        });

        it('getdownload asks Open Outputs in the case it names', async () => {
            off(MEMBER, CASE_A, EXP.OPEN);
            const list = { nCaseid: CASE_A, PageNumber: 1, cSortBy: 'N' };
            refusedWith(await http().get('/getdownload').query(list).set(bearer(MEMBER)), EXP.OPEN, 'list');
            expect((await http().get('/getdownload').query(list).set(bearer(COLLEAGUE))).status).toBe(200);
            expect(jobsService.getDownloadJobs).toHaveBeenCalledTimes(1);
        });

        it("get/url asks Download outputs in the package's stored case", async () => {
            off(MEMBER, CASE_A, EXP.DOWNLOAD);
            // get/url names only the package: its stored case is the one asked (a case in the query is refused by the DTO).
            refusedWith(await http().get('/get/url').query({ nDPid: JOB_A }).set(bearer(MEMBER)), EXP.DOWNLOAD, 'url');
            expect((await http().get('/get/url').query({ nDPid: JOB_A, nCaseid: CASE_B }).set(bearer(MEMBER))).status).toBe(400);
            expect(jobsService.getDownloadUrl).not.toHaveBeenCalled();
        });

        it('retryjob and startjob ask Regenerate outputs and what a new build would need (the stored includes)', async () => {
            off(MEMBER, CASE_A, EXP.REGENERATE);
            refusedWith(await http().post('/retryjob').set(bearer(MEMBER)).send({ nDPid: JOB_A }), EXP.REGENERATE, 'retry');
            refusedWith(await http().post('/startjob').set(bearer(MEMBER)).send({ jobId: JOB_A }), EXP.REGENERATE, 'start');
            keysOff.clear();
            off(MEMBER, CASE_A, EXP.BURN_MARKS); // JOB_A was built with annotate
            refusedWith(await http().post('/retryjob').set(bearer(MEMBER)).send({ nDPid: JOB_A }), EXP.BURN_MARKS, 'retry annotate');
            expect(work()).toBe(0);
        });

        it('deletejob and delete ask Delete outputs (and still no Export / Download, as today)', async () => {
            off(MEMBER, CASE_A, EXP.DELETE);
            refusedWith(await http().post('/deletejob').set(bearer(MEMBER)).send({ nDPid: JOB_A }), EXP.DELETE, 'deletejob');
            refusedWith(await http().post('/delete').set(bearer(MEMBER)).send({ nDPid: JOB_A }), EXP.DELETE, 'delete');
            expect(work()).toBe(0);
            expect(executeRef).not.toHaveBeenCalled();
        });

        it('ED is asked first (its sentence); a key read that fails is 503 and starts no work', async () => {
            edDenied.add(`${MEMBER}|${CASE_A}`);
            edSwitch.on = true;
            off(MEMBER, CASE_A, EXP.PREPARE);
            const ed = await prepare();
            expect(ed.status).toBe(403);
            expect(JSON.stringify(ed.body)).toContain('You do not have permission to export or download from this case.');
            edDenied.clear();
            keyDown.on = true;
            expect((await prepare()).status).toBe(503);
            expect((await http().get('/get/url').query({ nDPid: JOB_A }).set(bearer(MEMBER))).status).toBe(503);
            expect((await http().post('/delete').set(bearer(MEMBER)).send({ nDPid: JOB_A })).status).toBe(503);
            expect(work()).toBe(0);
        });

        it('a global admin is never refused by a key or the holder rule', async () => {
            for (const key of Object.values(EXP)) { off(ADMIN, CASE_A, key); off(ADMIN, CASE_B, key); }
            expect((await http().post('/startdownload').set(bearer(ADMIN)).send(pick(CASE_B, SEC_B, inc('annotate')))).status).toBe(201);
            expect((await http().get('/get/url').query({ nDPid: JOB_A }).set(bearer(ADMIN))).status).toBe(200);
            expect((await http().post('/retryjob').set(bearer(ADMIN)).send({ nDPid: JOB_B })).status).toBe(201);
        });
    });
});

describe('downloadapi delete: a package et_delete refused to delete keeps its Spaces folder', () => {
    const build = (answer: any) => {
        const db = { executeRef: jest.fn(async () => answer) };
        const deleteTarQueue = { add: jest.fn(async () => ({})) };
        const svc = new DownloadapiService(db as any, {} as any, {} as any, {} as any, {} as any, {} as any, {} as any, deleteTarQueue as any);
        return { svc, db, deleteTarQueue };
    };
    const sp = (row: Record<string, any>) => ({ success: true, data: [[{ msg: 1, cUrl: null, value: 'Deleted!', ...row }]] });

    beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
    afterAll(() => jest.restoreAllMocks());

    it('does not clear the folder when et_delete answers isNeedToClear false (the caller does not hold the package)', async () => {
        const { svc, db, deleteTarQueue } = build(sp({ isNeedToClear: false }));
        await expect(svc.deleteJob({ nDPid: JOB_A, nMasterid: MEMBER } as any)).resolves.toEqual({ msg: -1, value: 'This package is not in your downloads' });
        expect(db.executeRef).toHaveBeenCalledWith('delete', { nDPid: JOB_A, nMasterid: MEMBER }, 'download');
        expect(deleteTarQueue.add).not.toHaveBeenCalled();
    });

    it('clears the folder when et_delete deleted the package, or answers as an older SP does (true / null)', async () => {
        for (const isNeedToClear of [true, null, undefined]) {
            const { svc, deleteTarQueue } = build(sp({ isNeedToClear }));
            await expect(svc.deleteJob({ nDPid: JOB_A, nMasterid: MEMBER } as any)).resolves.toEqual({ msg: 1, value: 'Deleted!' });
            expect(deleteTarQueue.add).toHaveBeenCalledWith({ isJobDelete: true, nDPid: JOB_A }, expect.objectContaining({ jobId: JOB_A }));
        }
    });
});
