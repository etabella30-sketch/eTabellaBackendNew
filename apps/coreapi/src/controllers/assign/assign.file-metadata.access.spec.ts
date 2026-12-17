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
import { BundleCreationModule } from '../../modules/bundle/bundle-creation.module';
import { AssignService } from '../../services/assign/assign.service';
import { AssignController } from './assign.controller';

/*
 * GET /assign/file_metadata hands jBDids (a JSON array of document ids) to public.et_get_file_metadata, which answers
 * each document's name, description, date of interest and exhibit number by id alone, in whatever case it is (Part A:
 * a member of another case got both rows). Harness: BundleCreationModule's JwtMiddleware wiring, the real controller
 * and service, main.ts' global pipe and filter; Redis, the database and the access-limit gate are stand-ins.
 */

const D_A1 = 'd0000000-0000-4000-8000-0000000000a1';
const D_A2 = 'd0000000-0000-4000-8000-0000000000a2';
const D_B = 'd0000000-0000-4000-8000-0000000000b1';
const D_UNKNOWN = 'd0000000-0000-4000-8000-0000000000ff';

const world = caseObjectWorld({ document: { [D_A1]: CASE_A, [D_A2]: CASE_A, [D_B]: CASE_B } });
const ROWS = [{ nBundledetailid: D_A1, cFilename: 'a.pdf', cDesc: 'd', dIntrestDt: null, cExhibitno: 'E1' }];
const db = { rowQuery: world.rowQuery, executeRef: jest.fn(async () => ({ success: true, data: [ROWS] })) };

@Module({
    controllers: [AssignController],
    providers: [
        AssignService,
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: { insertLog: jest.fn(async () => undefined) } }, // LogInterceptor on assign's POST routes
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (BundleCreationModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to read these documents' };
const REQUIRED = { msg: -1, value: 'Document ids are required' };

describe('GET /assign/file_metadata: only an active member of every document\'s case (or a platform admin) reads it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const meta = (user: string, query: Record<string, string>) =>
        request(app.getHttpServer()).get('/assign/file_metadata').query(query).set(bearer(user));
    const ids = (list: unknown) => ({ jBDids: JSON.stringify(list) });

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

    it('refuses a member of another case, an inactive team row and an unknown document: 403, the SP not called', async () => {
        for (const [user, list] of [[STRANGER, [D_A1]], [INACTIVE, [D_A1]], [MEMBER, [D_B]], [MEMBER, [D_UNKNOWN]]] as const) {
            const res = await meta(user, ids(list));
            expect({ user, list, status: res.status }).toEqual({ user, list, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('one foreign document in the list refuses the whole request', async () => {
        expect((await meta(MEMBER, ids([D_A1, D_A2, D_B]))).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves an active member of the documents\' case, with the same SP arguments as before', async () => {
        const res = await meta(MEMBER, ids([D_A1, D_A2]));
        expect(res.status).toBe(200);
        expect(res.body).toEqual(ROWS);
        expect(db.executeRef.mock.calls).toEqual([['get_file_metadata', { jBDids: JSON.stringify([D_A1, D_A2]), nMasterid: MEMBER }]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('an empty list names no document: the SP answers it as before, nothing looked up', async () => {
        expect((await meta(MEMBER, ids([]))).status).toBe(200);
        expect(world.lookups()).toEqual([]);
    });

    it('refuses an ended member with the access-limit 403 and runs no SP', async () => {
        const res = await meta(ENDED, ids([D_A1]));
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves a platform admin for documents of any case, the access limit not asked', async () => {
        expect((await meta(ADMIN, ids([D_A1, D_B]))).status).toBe(200);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed list (one JSON string included: the SP cannot read it) and looks nothing up', async () => {
        for (const jBDids of ['not json', JSON.stringify(D_A1), '{}', JSON.stringify([D_A1, 'x']), JSON.stringify([D_A1.toUpperCase().replace(/-/g, '')])]) {
            const res = await meta(MEMBER, { jBDids });
            expect({ jBDids, status: res.status }).toEqual({ jBDids, status: 400 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REQUIRED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and runs no SP', async () => {
        world.failNext();
        const res = await meta(MEMBER, ids([D_A1]));
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect((await meta(STRANGER, { ...ids([D_A1]), nMasterid: MEMBER })).status).toBe(403);
        expect((await meta(MEMBER, { ...ids([D_A1]), nMasterid: STRANGER })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([['get_file_metadata', { jBDids: JSON.stringify([D_A1]), nMasterid: MEMBER }]]);
    });
});
