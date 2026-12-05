import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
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

const world = caseObjectWorld({ uploadRow: { [U_A]: CASE_A, [U_B]: CASE_B, [U_NONE]: null } });
const db = { rowQuery: world.rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1 }]] })) };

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

const REFUSED = { msg: -1, value: 'You are not permitted to replace this file' };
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
        expect(db.executeRef.mock.calls).toEqual([['upload_replacefile', { ...file(U_A, { cStatus: 'CF' }), nMasterid: MEMBER }]]);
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
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever user id the body carries', async () => {
        expect((await replace(STRANGER, file(U_A, { nMasterid: MEMBER }))).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect((await replace(MEMBER, file(U_A, { nMasterid: STRANGER }))).status).toBe(201);
        expect(db.executeRef.mock.calls[0][1]).toEqual({ ...file(U_A), nMasterid: MEMBER });
        expect(world.lookups()).toEqual([['uploadRow', STRANGER, [U_A]], ['uploadRow', MEMBER, [U_A]]]);
    });
});
