import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { CaseAccessGateService } from '@app/global/case-access';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { UploadService } from '../../services/upload/upload.service';
import { UploadController } from './upload.controller';
import { UPLOAD_ROUTE_ACCESS_SQL } from './upload-access';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { CASE_KEY_SQL } from '@app/global/utility/module-permission/case-keys';

// SEC-U1: every coreapi /upload route through a real Nest HTTP app wired like coreapi's UploadModule (the real
// controller and UploadService behind JwtMiddleware, main.ts's global ValidationPipe and HttpErrorFilter). The
// database is a small model of UPLOAD_ROUTE_ACCESS_SQL (which case each id is in, who is an active member or an
// active global admin; the statement itself runs in assets/sql-migrations/2026-12-05c_upload_gate_sql.test.sql);
// executeRef stands for the stored procedures, so "the SP was not called" is checked on it.

const SECRET = 'upload-route-access-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111';    // active member of CASE
const OUTSIDER = '22222222-2222-4222-8222-222222222222';  // active member of OTHER_CASE only
const ADMIN = '33333333-3333-4333-8333-333333333333';     // active global admin on no team
const OFF_ADMIN = '44444444-4444-4444-8444-444444444444'; // global admin whose account is inactive (the SQL: not an admin)
const OFF_MEMBER = '55555555-5555-4555-8555-555555555555'; // inactive TeamRelation row of CASE

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OTHER_CASE = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const id = (c: string, n: number) => `${c.slice(0, 8)}-0000-4000-8000-${String(n).padStart(12, '0')}`;
const SECTION = id(CASE, 1), BUNDLE = id(CASE, 2), UPID = id(CASE, 4), UDID = id(CASE, 5);
const O_SECTION = id(OTHER_CASE, 1), O_BUNDLE = id(OTHER_CASE, 2), O_UPID = id(OTHER_CASE, 4), O_UDID = id(OTHER_CASE, 5);
const UNKNOWN = 'deadbeef-dead-4bee-8eef-deadbeefdead';

const CASES = new Set([CASE, OTHER_CASE]);
const SECTION_CASE: Record<string, string> = { [SECTION]: CASE, [O_SECTION]: OTHER_CASE };
const BUNDLE_CASE: Record<string, string> = { [BUNDLE]: CASE, [O_BUNDLE]: OTHER_CASE };
const UPLOAD_CASE: Record<string, string> = { [UPID]: CASE, [O_UPID]: OTHER_CASE };
const ROW_CASE: Record<string, string> = { [UDID]: CASE, [O_UDID]: OTHER_CASE };
const MEMBERS: Record<string, string[]> = { [CASE]: [MEMBER], [OTHER_CASE]: [OUTSIDER] };
const ACTIVE_ADMINS = new Set([ADMIN]);

const lookup = { fail: false };
/** UPLOAD_ROUTE_ACCESS_SQL as the statement answers it. */
const rowQuery = jest.fn(async (sql: string, p: any[]) => {
    // Documents card S2: replacefile also asks View case and Replace duplicate documents; on here for everyone (the key
    // rule itself is pinned by upload.replacefile.access.spec.ts).
    if (sql === CASE_KEY_SQL) return { success: true, data: [{ ok: true }] };
    if (sql === CASE_OBJECTS_ACCESS_SQL.uploadRow) {
        // replacefile / ocrdata also keep the access-limit release's upload-row rule (Task 19 / 20), after allow().
        if (lookup.fail) return { success: false, error: 'db down' };
        const [user, ids] = p as [string, string[]];
        return {
            success: true,
            data: ids.map((x) => ({
                nRefid: x, nCaseid: ROW_CASE[x] ?? null, bAdmin: ACTIVE_ADMINS.has(user),
                bMember: !!ROW_CASE[x] && (MEMBERS[ROW_CASE[x]] ?? []).includes(user), bEnded: false,
            })),
        };
    }
    if (sql !== UPLOAD_ROUTE_ACCESS_SQL) return { success: false, error: 'unexpected SQL' };
    if (lookup.fail) return { success: false, error: 'db down' };
    const [user, c, s, bundles, up, ud] = p;
    const row = {
        nCaseCase: c && CASES.has(c) ? c : null,
        nSectionCase: s ? SECTION_CASE[s] ?? null : null,
        aBundleCases: (bundles as string[]).map((b) => BUNDLE_CASE[b] ?? null),
        nUploadCase: up ? UPLOAD_CASE[up] ?? null : null,
        nUploadRowCase: ud ? ROW_CASE[ud] ?? null : null,
    };
    const aCases = [...new Set([row.nCaseCase, row.nSectionCase, row.nUploadCase, row.nUploadRowCase, ...row.aBundleCases].filter(Boolean))];
    return {
        success: true,
        data: [{ ...row, aCases, bAdmin: ACTIVE_ADMINS.has(user), bMember: aCases.some((x) => (MEMBERS[x] ?? []).includes(user)) }],
    };
});
/** The stored procedures (and, from commit 2, et_pm_get_user_permission). */
/** UL / UM as et_pm_get_user_permission answers them: denied codes per user|case, switched-on codes, a failing read. */
const perm = { denied: new Map<string, string[]>(), on: [] as string[], fail: false };
const sp = jest.fn(async (fn: string, p: any): Promise<any> => {
    if (fn === 'pm_get_user_permission') {
        if (perm.fail) return { success: false, error: 'db down' };
        const denied = perm.denied.get(`${p.nMasterid}|${p.nCaseid}`) ?? null;
        return { success: true, data: [[{ msg: 1, jPermission: denied, jEnforced: perm.on }]] };
    }
    return { success: true, data: [[{ msg: 1 }]] };
});
const db = { rowQuery, executeRef: (fn: string, p: any) => sp(fn, p) };
const rds = { getValue: jest.fn(withActiveAccountCache(async (key: string) => JSON.stringify({ id: 'browser-1', a: key === `user/${ADMIN}` || key === `user/${OFF_ADMIN}` }))), deleteValue: jest.fn() };
const gate = { check: jest.fn(async (): Promise<any> => ({ kind: 'pass' })) };
const eventLog = { insertLog: jest.fn(async () => undefined) };
const CONFIG: Record<string, string> = { JWT_SECRET: SECRET };

@Module({
    controllers: [UploadController],
    providers: [
        UploadService,
        { provide: DbService, useValue: db },
        { provide: RedisDbService, useValue: rds },
        { provide: ConfigService, useValue: { get: (k: string) => CONFIG[k] } },
        { provide: CaseAccessGateService, useValue: gate },
        { provide: EventLogService, useValue: eventLog },
    ],
})
class ProbeModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer.apply(JwtMiddleware).forRoutes(UploadController);
    }
}

const token = (userId: string) => jwt.sign({ userId, broweserId: 'browser-1' }, SECRET);
const TREE = (bundle: string | null = null, parent: string | null = null) =>
    JSON.stringify([[1, 0, 'Folder', true, bundle, parent, null, null], [2, 1, 'a.pdf', false, 0, null, '10', 'PDF']]);

type Route = { method: 'GET' | 'POST'; path: string; payload: Record<string, unknown>; sp: string | null };
/** Every /upload route with a payload a member of CASE sends; sp = the procedure it runs (null: none). */
const ROUTES: Route[] = [
    { method: 'GET', path: 'casedetail', payload: { nCaseid: CASE }, sp: 'upload_getcasedetail' },
    { method: 'GET', path: 'sectiondetail', payload: { nSectionid: SECTION }, sp: 'upload_getsectiondetail' },
    { method: 'GET', path: 'bundle', payload: { nBundleid: BUNDLE }, sp: 'upload_getbundledetail' },
    { method: 'POST', path: 'uploadlog', payload: { nCaseid: CASE, nSectionid: SECTION, nBundleid: BUNDLE, nTotal: 2, nUPid: UPID, d: TREE() }, sp: null },
    { method: 'POST', path: 'checkduplicacy', payload: { nCaseid: CASE, nSectionid: SECTION, nBundleid: BUNDLE, nUPid: UPID, d: TREE(BUNDLE) }, sp: 'upload_checkduplicacy' },
    { method: 'GET', path: 'uploadsummary', payload: { nCaseid: CASE, nUPid: UPID, nSectionid: SECTION }, sp: 'upload_report_summary' },
    { method: 'GET', path: 'uploaddetail', payload: { nUPid: UPID }, sp: 'upload_report_detail' },
    { method: 'GET', path: 'uploadfilter', payload: { nCaseid: CASE }, sp: 'upload_report_filter' },
    { method: 'POST', path: 'replacefile', payload: { nUDid: UDID, cName: 'a.pdf', cSize: '10', cType: 'PDF' }, sp: 'upload_replacefile' },
    { method: 'POST', path: 'clear-completed', payload: { nCaseid: CASE, nSectionid: SECTION }, sp: 'upload_clearcompletes' },
    { method: 'GET', path: 'ocrdata', payload: { nUDid: UDID }, sp: 'ocr_data' },
];
const NAMES = ROUTES.map((r) => [`${r.method} /upload/${r.path}`, r] as const);

describe('coreapi /upload routes: only the caller\'s cases (SEC-U1, HTTP)', () => {
    let app: INestApplication;
    const call = (r: Route, user: string, over: Record<string, unknown> = {}) => {
        const payload = { ...r.payload, ...over };
        const req = r.method === 'GET'
            ? request(app.getHttpServer()).get(`/upload/${r.path}`).query(payload as any)
            : request(app.getHttpServer()).post(`/upload/${r.path}`).send(payload);
        return req.set('Authorization', `Bearer ${token(user)}`);
    };
    const errorBody = (res: any) => JSON.parse((typeof res.body === 'string' ? JSON.parse(res.body) : res.body).detailedError);
    const spCalls = () => sp.mock.calls.filter(([fn]) => fn !== 'pm_get_user_permission');
    const nothingRan = () => {
        expect(spCalls()).toEqual([]);
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    };

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [ProbeModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        app.useGlobalFilters(new HttpErrorFilter());
        await app.init();
    });
    afterAll(async () => {
        await app?.close();
        jest.restoreAllMocks();
    });
    beforeEach(() => {
        rowQuery.mockClear();
        sp.mockClear();
        eventLog.insertLog.mockClear();
        gate.check.mockReset().mockImplementation(async () => ({ kind: 'pass' }));
        lookup.fail = false;
        perm.denied.clear();
        perm.on = [];
        perm.fail = false;
    });

    describe.each(NAMES)('%s', (_name, r) => {
        it('a member of the case is answered as before, and the procedure runs as the token user', async () => {
            const res = await call(r, MEMBER);
            expect(res.status).toBeLessThan(300);
            if (r.sp) expect(spCalls()).toEqual([[r.sp, expect.objectContaining({ nMasterid: MEMBER })]]);
        });

        it('an active global admin on no team is answered', async () => {
            expect((await call(r, ADMIN)).status).toBeLessThan(300);
            if (r.sp) expect(spCalls().map(([fn]) => fn)).toEqual([r.sp]);
        });

        it('a user of another case gets 403 "Case access required" and nothing runs', async () => {
            const res = await call(r, OUTSIDER);
            expect(res.status).toBe(403);
            expect(errorBody(res)).toEqual({ msg: -1, value: 'Case access required' });
            nothingRan();
        });

        it('an admin whose account is inactive, and an inactive membership, are refused', async () => {
            expect((await call(r, OFF_ADMIN)).status).toBe(403);
            expect((await call(r, OFF_MEMBER)).status).toBe(403);
            nothingRan();
        });

        it('a failed look-up answers 500 and runs nothing (fail closed)', async () => {
            lookup.fail = true;
            const res = await call(r, MEMBER);
            expect(res.status).toBe(500);
            expect(errorBody(res)).toEqual({ msg: -1, value: 'Could not check access to this case.' });
            nothingRan();
        });

        it('the look-up gets the token user, never a body or query nMasterid', async () => {
            await call(r, MEMBER, { nMasterid: OUTSIDER });
            // One look-up (allow()); replacefile and ocrdata also run the access-limit release's upload-row rule after it.
            const calls = rowQuery.mock.calls.filter(([sql]) => sql === UPLOAD_ROUTE_ACCESS_SQL);
            expect(calls).toHaveLength(1);
            expect(calls[0][1][0]).toBe(MEMBER);
            // The key look-up (Documents card S2) names the case first and the token user second.
            expect(rowQuery.mock.calls.every(([sql, p]) => (sql === CASE_KEY_SQL ? p[1] : p[0]) === MEMBER)).toBe(true);
        });

        it('with the access limit on, an ended member gets the limit\'s 403 and nothing runs', async () => {
            const saved = process.env.CASE_ACCESS_ENFORCE;
            process.env.CASE_ACCESS_ENFORCE = 'true';
            gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE }));
            try {
                const res = await call(r, MEMBER);
                expect(res.status).toBe(403);
                expect(errorBody(res)).toEqual(expect.objectContaining({ cCode: 'case_access_ended', nCaseid: CASE }));
                nothingRan();
            } finally {
                if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
            }
        });
    });

    describe('ids that are missing, malformed, unknown or of two cases', () => {
        const route = (path: string) => ROUTES.find((r) => r.path === path)!;
        it.each([
            ['casedetail', 'nCaseid'],
            ['sectiondetail', 'nSectionid'],
            ['bundle', 'nBundleid'],
            ['uploaddetail', 'nUPid'],
            ['replacefile', 'nUDid'],
            ['ocrdata', 'nUDid'],
            ['clear-completed', 'nCaseid'],
            ['uploadsummary', 'nCaseid'],
            ['uploadfilter', 'nCaseid'],
            ['checkduplicacy', 'nCaseid'],
            ['checkduplicacy', 'nSectionid'],
            ['uploadlog', 'nCaseid'],
        ] as Array<[string, string]>)('%s without %s is a 400 and runs nothing', async (path, key) => {
            const res = await call(route(path), MEMBER, { [key]: undefined });
            expect(res.status).toBe(400);
            nothingRan();
            expect(rowQuery).not.toHaveBeenCalled();
        });

        it.each([
            ['checkduplicacy', { d: TREE('not-a-uuid') }],
            ['checkduplicacy', { d: TREE(null, 'nope') }],
            ['checkduplicacy', { d: '{"not":"a list"}' }],
            ['checkduplicacy', { d: 'not json' }],
        ] as Array<[string, Record<string, unknown>]>)('%s with %j is a 400 and runs nothing', async (path, over) => {
            const res = await call(route(path), MEMBER, over);
            expect(res.status).toBe(400);
            nothingRan();
        });

        it.each([
            ['checkduplicacy', { nSectionid: O_SECTION }],
            ['checkduplicacy', { nBundleid: O_BUNDLE }],
            ['checkduplicacy', { nUPid: O_UPID }],
            ['checkduplicacy', { d: TREE(O_BUNDLE) }],
            ['checkduplicacy', { d: TREE(null, O_BUNDLE) }],
            ['checkduplicacy', { nCaseid: OTHER_CASE }],
            ['uploadlog', { nSectionid: O_SECTION }],
            ['uploadsummary', { nUPid: O_UPID }],
            ['uploadsummary', { nSectionid: O_SECTION }],
            ['clear-completed', { nSectionid: O_SECTION }],
            ['replacefile', { nUDid: O_UDID }],
            ['ocrdata', { nUDid: O_UDID }],
            ['uploaddetail', { nUPid: O_UPID }],
            ['sectiondetail', { nSectionid: O_SECTION }],
            ['bundle', { nBundleid: O_BUNDLE }],
            ['checkduplicacy', { nUPid: UNKNOWN }],
            ['replacefile', { nUDid: UNKNOWN }],
            ['casedetail', { nCaseid: UNKNOWN }],
        ] as Array<[string, Record<string, unknown>]>)('%s by a member of CASE with %j is a 403 and runs nothing', async (path, over) => {
            const res = await call(route(path), MEMBER, over);
            expect(res.status).toBe(403);
            nothingRan();
        });

        it('an admin naming ids of two cases is refused too (the procedures would act across cases)', async () => {
            const res = await call(route('checkduplicacy'), ADMIN, { nSectionid: O_SECTION });
            expect(res.status).toBe(403);
            nothingRan();
        });

        it('a malformed id is refused before any look-up (400 from the DTO pipe)', async () => {
            const res = await call(route('replacefile'), MEMBER, { nUDid: 'x; drop table' });
            expect(res.status).toBe(400);
            expect(rowQuery).not.toHaveBeenCalled();
            nothingRan();
        });

        it('the empty values the clients send for an optional id still pass ("", 0, "null", nil uuid)', async () => {
            for (const nBundleid of ['', '0', 'null', '00000000-0000-0000-0000-000000000000']) {
                sp.mockClear();
                const res = await call(route('checkduplicacy'), MEMBER, { nBundleid, nUPid: '', d: TREE() });
                expect({ nBundleid, status: res.status }).toEqual({ nBundleid, status: 201 });
                expect(spCalls().map(([fn]) => fn)).toEqual(['upload_checkduplicacy']);
            }
        });
    });
    describe('UL + UM: the write routes refuse upload when UL or UM is denied and switched on', () => {
        const WRITES = ROUTES.filter((r) => ['checkduplicacy', 'replacefile', 'clear-completed'].includes(r.path));
        const READS = ROUTES.filter((r) => !WRITES.includes(r));
        const UPLOAD_REFUSED = { msg: -1, value: 'You do not have permission to upload to this case.' };
        const permReads = () => sp.mock.calls.filter(([fn]) => fn === 'pm_get_user_permission');

        describe.each(WRITES.map((r) => [`${r.method} /upload/${r.path}`, r] as const))('%s', (_name, r) => {
            it.each([['UL'], ['UM']])('%s denied and switched on: 403 with the upload sentence, nothing written', async (code) => {
                perm.denied.set(`${MEMBER}|${CASE}`, [code]);
                perm.on = ['UL', 'UM'];
                const res = await call(r, MEMBER);
                expect(res.status).toBe(403);
                expect(errorBody(res)).toEqual(UPLOAD_REFUSED);
                nothingRan();
            });

            it('denied but switched off: answered as before', async () => {
                perm.denied.set(`${MEMBER}|${CASE}`, ['UL', 'UM']);
                perm.on = ['ED'];
                expect((await call(r, MEMBER)).status).toBeLessThan(300);
                expect(spCalls().map(([fn]) => fn)).toEqual([r.sp]);
            });

            it('reads the permission of the token user in the resolved case, once, after membership', async () => {
                await call(r, MEMBER, { nMasterid: OUTSIDER });
                expect(permReads()).toEqual([['pm_get_user_permission', { nCaseid: CASE, nMasterid: MEMBER }]]);
            });

            it('a non-member is refused by membership before any permission read', async () => {
                perm.on = ['UL', 'UM'];
                expect((await call(r, OUTSIDER)).status).toBe(403);
                expect(permReads()).toEqual([]);
            });

            it('an active global admin is never blocked (no read)', async () => {
                perm.denied.set(`${ADMIN}|${CASE}`, ['UL', 'UM']);
                perm.on = ['UL', 'UM'];
                expect((await call(r, ADMIN)).status).toBeLessThan(300);
                expect(permReads()).toEqual([]);
            });

            it('a failed permission read is a 503 "Try again" and nothing is written', async () => {
                perm.fail = true;
                const res = await call(r, MEMBER);
                expect(res.status).toBe(503);
                expect(errorBody(res)).toEqual({ msg: -1, value: 'Try again' });
                nothingRan();
            });
        });

        it.each(READS.map((r) => [`${r.method} /upload/${r.path}`, r] as const))('%s: a UL/UM-denied member still reads the upload history (no permission read)', async (_name, r) => {
            perm.denied.set(`${MEMBER}|${CASE}`, ['UL', 'UM']);
            perm.on = ['UL', 'UM'];
            expect((await call(r, MEMBER)).status).toBeLessThan(300);
            expect(permReads()).toEqual([]);
        });
    });
});
