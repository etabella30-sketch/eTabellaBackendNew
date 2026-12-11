import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { CASE_KEY_DENIED, CASE_KEY_SQL, DOCS_SERVICE_KEYS, VIEW_CASE_KEY } from '@app/global/utility/module-permission/case-keys';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectRows, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { UPLOAD_CASE_INVALID, UPLOAD_CASE_REFUSED, UPLOAD_ROUTE_ACCESS_SQL } from './upload-access';
import { UploadModule } from '../../modules/upload/upload.module';
import { UploadService } from '../../services/upload/upload.service';
import { UploadController } from './upload.controller';

/*
 * POST /upload/replacefile (coreapi) hands the body to public.et_upload_replacefile, which overwrites the
 * UploadDetail row nUDid (name, size, type, status 'F') and, for cStatus 'CF', sets that row's document
 * (BundleDetail.cStatus) to 'F', by the id alone, in whatever case it is. Harness: UploadModule's own wiring
 * (JwtMiddleware on UploadController), the real controller and service, main.ts' pipe and filter; only Redis, the
 * database and the access-limit gate are stand-ins. Rule: the upload app's (apps/upload/src/auth/upload-access.ts,
 * UPLOAD_CASE_ACCESS_SQL): a platform admin or an active member of the case the row's upload job is in.
 */

const U_A = 'e0000000-0000-4000-8000-00000000000a'; // an upload row of a CASE_A upload job
const U_B = 'e0000000-0000-4000-8000-00000000000b';
const U_NONE = 'e0000000-0000-4000-8000-00000000000e'; // an upload row whose job has no case
const U_UNKNOWN = 'e0000000-0000-4000-8000-00000000000f';

const OBJECTS = { uploadRow: { [U_A]: CASE_A, [U_B]: CASE_B, [U_NONE]: null } };
const world = caseObjectWorld(OBJECTS);
/**
 * The merge with fix/rt-qa-2026-10-28 (SEC-U1) runs UploadController.allow() first: UPLOAD_ROUTE_ACCESS_SQL, answered
 * here from the same world (the route names an upload row only). Its refusals are SEC-U1's ('Case access required',
 * 400 'Invalid case or upload id.'); this rule (Task 19 / 20) then runs as before. world.lookups() lists this rule's
 * look-ups only.
 */
/** Documents card S2: et_my_case_allows answers ok for every key but those in keys.off, or fails when keys.fail. */
const keys = { off: new Set<string>(), fail: false };
const routeRowQuery = jest.fn(async (sql: string, p: any[]): Promise<any> => {
    if (sql === CASE_KEY_SQL) return keys.fail ? { success: false } : { success: true, data: [{ ok: !keys.off.has(p[2]) }] };
    if (sql !== UPLOAD_ROUTE_ACCESS_SQL) return world.rowQuery(sql, p);
    const [user, , , , , nUDid] = p;
    const [row] = caseObjectRows(OBJECTS, 'uploadRow', user, [nUDid]);
    return {
        success: true,
        data: [{
            nCaseCase: null, nSectionCase: null, aBundleCases: [], nUploadCase: null, nUploadRowCase: row.nCaseid,
            aCases: row.nCaseid ? [row.nCaseid] : [], bAdmin: row.bAdmin, bMember: row.bMember,
        }],
    };
});
const db = { rowQuery: routeRowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1 }]] })) };
/** The stored-procedure calls (replacefile also reads UL / UM through pm_get_user_permission since SEC-U1). */
const spCalls = () => db.executeRef.mock.calls.filter(([fn]) => fn !== 'pm_get_user_permission');

@Module({
    controllers: [UploadController],
    providers: [
        UploadService,
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: { log: jest.fn() } }, // LogInterceptor on upload/uploadlog
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (UploadModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = UPLOAD_CASE_REFUSED(); // SEC-U1's allow() answers first; Task 19's own text: 'You are not permitted to replace this file'
const file = (nUDid: unknown, extra: Record<string, unknown> = {}) => ({ nUDid, cName: 'Exhibit 4.pdf', cSize: '2048', cType: 'application/pdf', ...extra });

describe('POST /upload/replacefile: only an active member of the upload\'s case (or a platform admin) overwrites the row', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const replace = (user: string, body: Record<string, unknown>) =>
        request(app.getHttpServer()).post('/upload/replacefile').set(bearer(user)).send(body);

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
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
        jest.clearAllMocks();
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });

    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });

    it('refuses a member of another case, an inactive team row, an unknown row and a row with no case: 403, nothing written', async () => {
        for (const [user, nUDid] of [[STRANGER, U_A], [INACTIVE, U_A], [MEMBER, U_B], [MEMBER, U_UNKNOWN], [MEMBER, U_NONE]]) {
            const res = await replace(user, file(nUDid, { cStatus: 'CF' }));
            expect({ user, nUDid, status: res.status }).toEqual({ user, nUDid, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('overwrites for an active member of the row\'s case, with the same SP arguments as before', async () => {
        const res = await replace(MEMBER, file(U_A, { cStatus: 'CF' }));
        expect(res.status).toBe(201);
        expect(res.body).toEqual({ msg: 1 });
        expect(spCalls()).toEqual([['upload_replacefile', { ...file(U_A, { cStatus: 'CF' }), nMasterid: MEMBER }]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses an ended member with the access-limit 403 and writes nothing', async () => {
        const res = await replace(ENDED, file(U_A));
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('overwrites for a platform admin in any case, without asking the access-limit gate', async () => {
        for (const nUDid of [U_A, U_B]) expect((await replace(ADMIN, file(nUDid))).status).toBe(201);
        expect(db.executeRef).toHaveBeenCalledTimes(2);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed, nil or missing row id, and looks nothing up', async () => {
        for (const nUDid of ['not-a-uuid', '00000000-0000-0000-0000-000000000000', undefined, null]) {
            const res = await replace(MEMBER, file(nUDid));
            expect({ nUDid, status: res.status }).toEqual({ nUDid, status: 400 });
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and writes nothing', async () => {
        world.failNext();
        const res = await replace(MEMBER, file(U_A));
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        // allow() read UL / UM (pm_get_user_permission) before this rule's look-up failed; no procedure ran.
        expect(spCalls()).toEqual([]);
    });

    describe('Documents card S2: Replace duplicate documents', () => {
        afterEach(() => { keys.off.clear(); keys.fail = false; });

        it('a member of the row\'s case without the key is refused with the sentence and the key; nothing written', async () => {
            keys.off.add(DOCS_SERVICE_KEYS.REPLACE_DUPLICATES);
            const res = await replace(MEMBER, file(U_A));
            expect(res.status).toBe(403);
            const s = CASE_KEY_DENIED[DOCS_SERVICE_KEYS.REPLACE_DUPLICATES];
            expect(res.body.message).toBe(s);
            expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: s, message: s, cCode: 'permission_denied', cKey: DOCS_SERVICE_KEYS.REPLACE_DUPLICATES });
            expect(db.rowQuery).toHaveBeenCalledWith(CASE_KEY_SQL, [CASE_A, MEMBER, DOCS_SERVICE_KEYS.REPLACE_DUPLICATES]);
            expect(spCalls()).toEqual([]);
        });

        it('without View case the member is refused for View case; a failed key read is 503 "Try again"; nothing written', async () => {
            keys.off.add(VIEW_CASE_KEY);
            expect(JSON.parse((await replace(MEMBER, file(U_A))).body.detailedError)).toMatchObject({ cKey: VIEW_CASE_KEY });
            keys.off.clear();
            keys.fail = true;
            const down = await replace(MEMBER, file(U_A));
            expect(down.status).toBe(503);
            expect(spCalls()).toEqual([]);
        });

        it('a platform admin is not asked for keys', async () => {
            keys.fail = true;
            expect((await replace(ADMIN, file(U_A))).status).toBe(201);
            expect(db.rowQuery.mock.calls.some(([sql]) => sql === CASE_KEY_SQL)).toBe(false);
        });
    });

    it('checks the token user, whatever user id the body carries', async () => {
        expect((await replace(STRANGER, file(U_A, { nMasterid: MEMBER }))).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect((await replace(MEMBER, file(U_A, { nMasterid: STRANGER }))).status).toBe(201);
        expect(spCalls()[0][1]).toEqual({ ...file(U_A), nMasterid: MEMBER });
        // STRANGER is refused by allow() before this rule's look-up; both look-ups ran as the token user.
        expect(world.lookups()).toEqual([['uploadRow', MEMBER, [U_A]]]);
        expect(routeRowQuery.mock.calls.filter(([sql]) => sql === UPLOAD_ROUTE_ACCESS_SQL).map(([, p]) => p[0])).toEqual([STRANGER, MEMBER]);
    });
});
