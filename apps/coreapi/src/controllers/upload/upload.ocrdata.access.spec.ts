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
    ADMIN, bearer, CASE_A, CASE_B, caseObjectRows, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { UPLOAD_CASE_INVALID, UPLOAD_CASE_REFUSED, UPLOAD_ROUTE_ACCESS_SQL } from './upload-access';
import { UploadModule } from '../../modules/upload/upload.module';
import { UploadService } from '../../services/upload/upload.service';
import { UploadController } from './upload.controller';

/*
 * GET /upload/ocrdata hands nUDid to public.et_ocr_data (ref 2), which answers the OCR log of that upload row (its
 * document id, file name, status, page counts) by the id alone, in whatever case it is (Part A: a member of another
 * case got the rows). Harness: UploadModule's own wiring (JwtMiddleware on UploadController), the real controller and
 * service, main.ts' pipe and filter; Redis, the database and the access-limit gate are stand-ins. Rule: replacefile's
 * (the case of the row's upload job, CASE_OBJECTS_ACCESS_SQL.uploadRow): a platform admin or an active member of it.
 */

const U_A = 'e0000000-0000-4000-8000-00000000000a';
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
const routeRowQuery = jest.fn(async (sql: string, p: any[]): Promise<any> => {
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
const ROWS = [{ nBundledetailid: 'd0000000-0000-4000-8000-0000000000a1', cFilename: 'a.pdf', cStatus: 'C', nTotal: 3, nDone: 3 }];
const db = { rowQuery: routeRowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: ROWS })) };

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

// SEC-U1's allow() answers first; Task 20's own texts: 'You are not permitted to read this upload', 'Upload id is required'.
const REFUSED = UPLOAD_CASE_REFUSED();
const REQUIRED = UPLOAD_CASE_INVALID();

describe('GET /upload/ocrdata: only an active member of the upload\'s case (or a platform admin) reads its OCR log', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const ocr = (user: string, query: Record<string, string>) =>
        request(app.getHttpServer()).get('/upload/ocrdata').query(query).set(bearer(user));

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

    it('refuses a member of another case, an inactive team row, an unknown row and a row with no case: 403, the SP not called', async () => {
        for (const [user, nUDid] of [[STRANGER, U_A], [INACTIVE, U_A], [MEMBER, U_B], [MEMBER, U_UNKNOWN], [MEMBER, U_NONE]] as const) {
            const res = await ocr(user, { nUDid });
            expect({ user, nUDid, status: res.status }).toEqual({ user, nUDid, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves an active member of the upload\'s case, with the same SP arguments as before', async () => {
        const res = await ocr(MEMBER, { nUDid: U_A });
        expect(res.status).toBe(200);
        expect(res.body).toEqual(ROWS);
        expect(db.executeRef.mock.calls).toEqual([['ocr_data', { nUDid: U_A, nMasterid: MEMBER, ref: 2 }]]);
        expect(world.lookups()).toEqual([['uploadRow', MEMBER, [U_A]]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses an ended member with the access-limit 403 and runs no SP', async () => {
        const res = await ocr(ENDED, { nUDid: U_A });
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves a platform admin in any case, the access limit not asked', async () => {
        expect((await ocr(ADMIN, { nUDid: U_B })).status).toBe(200);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a missing or malformed upload id and looks nothing up', async () => {
        for (const query of [{}, { nUDid: '' }, { nUDid: '0' }, { nUDid: 'abc' }]) {
            const res = await ocr(MEMBER, query);
            expect({ query, status: res.status }).toEqual({ query, status: 400 });
        }
        expect(JSON.parse((await ocr(MEMBER, {})).body.detailedError)).toEqual(REQUIRED);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and runs no SP', async () => {
        world.failNext();
        const res = await ocr(MEMBER, { nUDid: U_A });
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect((await ocr(STRANGER, { nUDid: U_A, nMasterid: MEMBER })).status).toBe(403);
        expect((await ocr(MEMBER, { nUDid: U_A, nMasterid: STRANGER })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([['ocr_data', { nUDid: U_A, nMasterid: MEMBER, ref: 2 }]]);
    });
});
