import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { getQueueToken } from '@nestjs/bull';
import { Test } from '@nestjs/testing';
import * as cookieParser from 'cookie-parser';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { LogService } from '@app/global/utility/log/log.service';
import { UploadModule } from '../../upload.module';
import { UploadService } from '../../upload.service';
import { ChunksUploadService } from '../../services/chunks-upload/chunks-upload.service';
import { UtilityService } from '../../services/utility/utility.service';
import { QueueManageService } from '../../services/queue-manage/queue-manage.service';
import { ChunkManagementController } from './chunk-management.controller';
import { UPLOAD_JOBS_ACCESS_SQL } from '../../auth/upload-access';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';

/*
 * Task 20 item 11: POST /upload/set-upload-status and POST /upload/upload-job (chunk-management.controller.ts) name
 * upload jobs (UploadMaster.nUPid) only, and wrote / cleared the Redis status of any job, in any case, for any signed-in
 * caller: set-upload-status sets `file:status:<nUPid>`; upload-job deletes it, reads `task:<nUPid>:count` and may clear
 * that counter. They now resolve every job's case on the server (UploadMaster.nCaseid) and apply the upload app's own
 * rule, the one GET /upload/status uses (chunks-upload.service.ts: assertUploadCaseAccess, then
 * assertUploadWithinLimit), before any Redis call: a global admin or an active member of the case, every job in it, the
 * access limit after. One refused job refuses the whole request.
 *
 * Real HTTP app: ChunkManagementController with the real ChunksUploadService, the app's JwtMiddleware +
 * UploadCallerMiddleware (UploadModule.configure) and the app's ValidationPipe. Postgres is a model of the rule, Redis
 * a set of mocks. No upload service, Redis, storage or network is started or called.
 */

const SECRET = 'upload-status-job-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111';  // active member of CASE
const BOTH = '22222222-2222-4222-8222-222222222222';    // active member of CASE and OTHER_CASE
const OUTSIDER = '33333333-3333-4333-8333-333333333333'; // active member of OTHER_CASE only
const ADMIN = '44444444-4444-4444-8444-444444444444';   // global admin, on no team
const ENDED = '55555555-5555-4555-8555-555555555555';   // on CASE's team, access ended

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OTHER_CASE = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const UPID = 'aaaaaaaa-0000-4000-8000-000000000001';
const UPID2 = 'aaaaaaaa-0000-4000-8000-000000000002';
const O_UPID = 'bbbbbbbb-0000-4000-8000-000000000001';
const NOCASE_UPID = 'cccccccc-0000-4000-8000-000000000001';
const UNKNOWN_UPID = 'dddddddd-0000-4000-8000-000000000001';
const NIL = '00000000-0000-0000-0000-000000000000';

const TEAMS: Record<string, string[]> = { [CASE]: [MEMBER, BOTH, ENDED], [OTHER_CASE]: [BOTH, OUTSIDER] };
const JOB_CASE: Record<string, string | null> = { [UPID]: CASE, [UPID2]: CASE, [O_UPID]: OTHER_CASE, [NOCASE_UPID]: null };
const mayUse = (user: string, c: string) => user === ADMIN || (TEAMS[c] ?? []).includes(user);

let failLookup: 'throw' | 'fail' | null = null;
/** The upload app's rule as its SQL states it (param shapes as in upload.case-access.spec.ts), plus the job-case look-up. */
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (failLookup === 'throw') throw new Error('connect ECONNREFUSED 10.0.0.9:5432 relation "secret_table"');
    if (failLookup === 'fail') return { success: false, error: 'relation "secret_table" does not exist' };
    if (sql === UPLOAD_JOBS_ACCESS_SQL) {
        // SEC-U1 (fix/rt-qa-2026-10-28), kept beside Task 20's rule: every job is an UploadMaster row, and the caller an
        // active admin or a member of every job's case. Not one of ruleLookups() (two params).
        const [user, ids] = params as [string, string[]];
        const cases = ids.map((id) => (id in JOB_CASE ? JOB_CASE[id] : undefined));
        return {
            success: true,
            data: [{
                bFound: cases.every((c) => c !== undefined), bAdmin: user === ADMIN,
                bAllowed: user === ADMIN || cases.every((c) => !!c && mayUse(user, c)),
                aCases: [...new Set(cases.filter((c): c is string => !!c))],
            }],
        };
    }
    if (params.length === 1 && Array.isArray(params[0]) && sql.includes('"UploadMaster"')) {
        return { success: true, data: params[0].map((id: string) => ({ nUPid: id, nCaseid: id in JOB_CASE ? JOB_CASE[id] : null })) };
    }
    if (params.length === 7) {
        const [user, c, , , , uploads] = params;
        return {
            success: true,
            data: [{
                bCase: c in TEAMS, bAllowed: mayUse(user, c), bSectionInCase: true, bBundleInCase: true, bDocumentsInCase: true,
                bUploadsInCase: uploads.every((x: string) => JOB_CASE[x] === c), bUploadRowsInCase: true,
            }],
        };
    }
    if (params.length === 1 && typeof params[0] === 'string') return { success: true, data: [{ bAdmin: params[0] === ADMIN }] };
    return { success: false, error: 'unexpected query' };
});
/** The SQL calls made after sign-in that look at upload jobs or the case rule (not the access-limit admin test). */
const ruleLookups = () => rowQuery.mock.calls.filter(([, p]) => p.length === 7 || (p.length === 1 && Array.isArray(p[0])));

const rds = {
    getValue: jest.fn(withActiveAccountCache(async (key: string) => {
        const user = /^user\/(.+)$/.exec(key)?.[1];
        return user ? JSON.stringify({ id: 'browser-1', a: user === ADMIN }) : null;
    })),
    setValue: jest.fn(async () => undefined),
    deleteValue: jest.fn(async () => undefined),
    count: jest.fn(async () => 0),
    deleteChunks: jest.fn(async () => undefined),
};
/** Every Redis call other than JwtMiddleware's session read. */
const redisWrites = () => [rds.setValue, rds.deleteValue, rds.count, rds.deleteChunks].reduce((n, fn) => n + fn.mock.calls.length, 0);
const gate = { check: jest.fn(async (caller: any, sources: any[]): Promise<any> => (caller?.userId === ENDED ? { kind: 'ended', nCaseid: sources[0]?.nCaseid } : { kind: 'pass' })) };
const queue = () => ({ on: jest.fn(), add: jest.fn(async () => ({ id: 1 })), clean: jest.fn(async () => []) });
const queues = { 'file-merge': queue(), 'sequence-file-merge': queue(), 'fileocr-process': queue(), convert: queue() };
const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn(), report: jest.fn(), log: jest.fn() };

@Module({
    controllers: [ChunkManagementController],
    providers: [
        UploadService, ChunksUploadService,
        { provide: ConfigService, useValue: { get: (key: string) => (key === 'JWT_SECRET' ? SECRET : undefined) } },
        { provide: RedisDbService, useValue: rds },
        { provide: DbService, useValue: { rowQuery, executeRef: jest.fn(async () => ({ success: true, data: [[]] })) } },
        { provide: CaseAccessGateService, useValue: gate },
        { provide: LogService, useValue: logs },
        { provide: UtilityService, useValue: {} },
        { provide: QueueManageService, useValue: {} },
        ...Object.entries(queues).map(([name, value]) => ({ provide: getQueueToken(name), useValue: value })),
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (UploadModule.prototype as any).configure.call(this, consumer);
    }
}

const token = (user: string) => ({ Authorization: `Bearer ${jwt.sign({ userId: user, broweserId: 'browser-1' }, SECRET)}` });
const settle = () => new Promise((r) => setTimeout(r, 30));
const job = (nUPid: unknown, over: Record<string, unknown> = {}) => ({ nUPid, nTotal: 3, nComplete: 3, nFailed: 0, ...over });

describe('upload app: set-upload-status and upload-job act only on upload jobs of the caller\'s cases (Task 20)', () => {
    let app: INestApplication;
    const savedEnforce = process.env.CASE_ACCESS_ENFORCE;
    const status = (user: string, body: Record<string, unknown>) => request(app.getHttpServer()).post('/upload/set-upload-status').set(token(user)).send(body);
    const uploadJob = (user: string, body: Record<string, unknown>) => request(app.getHttpServer()).post('/upload/upload-job').set(token(user)).send(body);

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        jest.spyOn(console, 'warn').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.use(cookieParser());
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        await app.init();
    });

    afterAll(async () => {
        await app?.close();
        if (savedEnforce === undefined) delete process.env.CASE_ACCESS_ENFORCE;
        else process.env.CASE_ACCESS_ENFORCE = savedEnforce;
        jest.restoreAllMocks();
    });

    beforeEach(() => {
        jest.clearAllMocks();
        failLookup = null;
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });

    describe('POST /upload/set-upload-status', () => {
        it('a member of the job\'s case: the status is written as before', async () => {
            const res = await status(MEMBER, { nUPid: UPID, nTotal: 4 });
            expect(res.status).toBe(201);
            expect(res.body).toEqual({ msg: 1 });
            expect(rds.setValue).toHaveBeenCalledTimes(1);
            expect(rds.setValue).toHaveBeenCalledWith(`file:status:${UPID}`, JSON.stringify({ nUPid: UPID, nTotal: 4, nMasterid: MEMBER }), 24 * 3600);
        });

        it('a member of another case is refused (403) before any Redis write', async () => {
            const res = await status(OUTSIDER, { nUPid: UPID, nTotal: 4 });
            expect(res.status).toBe(403);
            expect(res.body.message).toBe('You are not permitted to use this case');
            await settle();
            expect(redisWrites()).toBe(0);
        });

        it('an unknown job, or one with no case, is refused, a global admin included', async () => {
            for (const [user, nUPid] of [[MEMBER, UNKNOWN_UPID], [ADMIN, UNKNOWN_UPID], [ADMIN, NOCASE_UPID]]) {
                const res = await status(user, { nUPid, nTotal: 4 });
                expect({ user, nUPid, status: res.status }).toEqual({ user, nUPid, status: 403 });
            }
            await settle();
            expect(redisWrites()).toBe(0);
        });

        it('an ended member is refused with the access limit\'s 403, no write', async () => {
            const res = await status(ENDED, { nUPid: UPID, nTotal: 4 });
            expect(res.status).toBe(403);
            expect(res.body).toMatchObject({ cCode: expect.any(String), nCaseid: CASE });
            await settle();
            expect(redisWrites()).toBe(0);
        });

        it('a global admin may set the status of any case\'s job', async () => {
            const res = await status(ADMIN, { nUPid: O_UPID, nTotal: 2 });
            expect(res.status).toBe(201);
            expect(rds.setValue).toHaveBeenCalledWith(`file:status:${O_UPID}`, expect.any(String), 24 * 3600);
        });

        it('a malformed or nil job id is a 400 with nothing looked up or written', async () => {
            for (const nUPid of ['abc', NIL]) {
                const res = await status(MEMBER, { nUPid, nTotal: 4 });
                expect({ nUPid, status: res.status }).toEqual({ nUPid, status: 400 });
            }
            await settle();
            expect(ruleLookups()).toHaveLength(0);
            expect(redisWrites()).toBe(0);
        });

        it('no job id or no total writes nothing, as before (no look-up)', async () => {
            for (const body of [{ nTotal: 4 }, { nUPid: UPID, nTotal: 0 }]) {
                const res = await status(MEMBER, body);
                expect(res.status).toBe(201);
                expect(res.body).toEqual({ msg: 1 });
            }
            await settle();
            expect(ruleLookups()).toHaveLength(0);
            expect(redisWrites()).toBe(0);
        });

        it('a failed look-up is a 500 with fixed text and no write', async () => {
            for (const mode of ['throw', 'fail'] as const) {
                failLookup = mode;
                const res = await status(MEMBER, { nUPid: UPID, nTotal: 4 });
                expect(res.status).toBe(500);
                expect(res.body.message).toBe('Could not check access to this case');
                expect(JSON.stringify(res.body)).not.toMatch(/secret_table|ECONNREFUSED|5432/);
            }
            await settle();
            expect(redisWrites()).toBe(0);
        });

        it('checks the token user, whatever nMasterid the body carries', async () => {
            const res = await status(OUTSIDER, { nUPid: UPID, nTotal: 4, nMasterid: MEMBER });
            expect(res.status).toBe(403);
            expect(ruleLookups().every(([, p]) => p.length === 1 || p[0] === OUTSIDER)).toBe(true);
            expect(ruleLookups().some(([, p]) => p[0] === OUTSIDER)).toBe(true);
        });
    });

    describe('POST /upload/upload-job', () => {
        it('a member of the jobs\' case: the status keys are cleared and counted as before', async () => {
            const res = await uploadJob(MEMBER, { jUPids: [job(UPID), job(UPID2)] });
            expect(res.status).toBe(201);
            expect(res.body).toEqual({ msg: 1 });
            await settle();
            expect(rds.deleteValue).toHaveBeenCalledWith(`file:status:${UPID}`);
            expect(rds.deleteValue).toHaveBeenCalledWith(`file:status:${UPID2}`);
            expect(rds.count.mock.calls).toEqual([[`task:${UPID}:count`], [`task:${UPID2}:count`]]);
        });

        it('one job of another case refuses the whole list (403) before any Redis call', async () => {
            const res = await uploadJob(MEMBER, { jUPids: [job(UPID), job(O_UPID)] });
            expect(res.status).toBe(403);
            await settle();
            expect(redisWrites()).toBe(0);
        });

        it('a member of another case is refused; an unknown or caseless job refuses the list', async () => {
            for (const [user, ids] of [[OUTSIDER, [UPID]], [MEMBER, [UPID, UNKNOWN_UPID]], [ADMIN, [UPID, NOCASE_UPID]]] as const) {
                const res = await uploadJob(user, { jUPids: ids.map((id) => job(id)) });
                expect({ user, ids, status: res.status }).toEqual({ user, ids, status: 403 });
            }
            await settle();
            expect(redisWrites()).toBe(0);
        });

        it('a member of both cases may close jobs of both; a global admin may close any', async () => {
            for (const user of [BOTH, ADMIN]) {
                rds.deleteValue.mockClear();
                const res = await uploadJob(user, { jUPids: [job(UPID), job(O_UPID)] });
                expect({ user, status: res.status }).toEqual({ user, status: 201 });
                await settle();
                expect(rds.deleteValue).toHaveBeenCalledWith(`file:status:${UPID}`);
                expect(rds.deleteValue).toHaveBeenCalledWith(`file:status:${O_UPID}`);
            }
        });

        it('an ended member is refused with the access limit\'s 403, no Redis call', async () => {
            const res = await uploadJob(ENDED, { jUPids: [job(UPID)] });
            expect(res.status).toBe(403);
            expect(res.body).toMatchObject({ nCaseid: CASE });
            await settle();
            expect(redisWrites()).toBe(0);
        });

        it('a malformed list is a 400 with nothing looked up or written', async () => {
            for (const jUPids of [[job('abc')], [job(NIL)], [job(UPID), null], [job(UPID), 'x'], Array(501).fill(0).map(() => job(UPID))]) {
                const res = await uploadJob(MEMBER, { jUPids });
                expect(res.status).toBe(400);
            }
            await settle();
            expect(ruleLookups()).toHaveLength(0);
            expect(redisWrites()).toBe(0);
        });

        it('an empty list does nothing, as before (no look-up)', async () => {
            const res = await uploadJob(MEMBER, { jUPids: [] });
            expect(res.status).toBe(201);
            expect(res.body).toEqual({ msg: 1 });
            await settle();
            expect(ruleLookups()).toHaveLength(0);
            expect(redisWrites()).toBe(0);
        });

        it('a failed look-up is a 500 with fixed text and no Redis call', async () => {
            failLookup = 'throw';
            const res = await uploadJob(MEMBER, { jUPids: [job(UPID)] });
            expect(res.status).toBe(500);
            expect(res.body.message).toBe('Could not check access to this case');
            expect(JSON.stringify(res.body)).not.toMatch(/secret_table|ECONNREFUSED|5432/);
            await settle();
            expect(redisWrites()).toBe(0);
        });

        it('checks the token user, whatever nMasterid the body carries', async () => {
            const res = await uploadJob(OUTSIDER, { jUPids: [job(UPID)], nMasterid: MEMBER });
            expect(res.status).toBe(403);
            expect(ruleLookups().some(([, p]) => p[0] === OUTSIDER)).toBe(true);
            expect(ruleLookups().some(([, p]) => p[0] === MEMBER)).toBe(false);
        });
    });
});
