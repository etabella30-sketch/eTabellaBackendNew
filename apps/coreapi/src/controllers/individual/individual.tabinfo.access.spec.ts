import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { IndividualModule } from '../../modules/individual/individual.module';
import { IndividualService } from '../../services/individual/individual.service';
import { UtilityService } from '../../services/utility/utility.service';
import { IndividualController } from './individual.controller';

/*
 * GET /individual/tabinfo hands jFiles (a JSON array of document ids, or one JSON string) to public.et_individual_tabs,
 * which answers each document's name and storage path (cPath as "originalPath") by id alone, in whatever case it is
 * (Part A: a member of another case got both rows). The harness is IndividualModule's own JwtMiddleware wiring, the
 * real controller and service, main.ts' global pipe and filter; Redis, the database and the access-limit gate are
 * stand-ins. Rule: the token user must be a platform admin or an active member of every document's case, and with
 * the access limit on their access to it must not have ended.
 */

const D_A1 = 'd0000000-0000-4000-8000-0000000000a1';
const D_A2 = 'd0000000-0000-4000-8000-0000000000a2';
const D_B = 'd0000000-0000-4000-8000-0000000000b1';
const D_UNKNOWN = 'd0000000-0000-4000-8000-0000000000ff';

const world = caseObjectWorld({ document: { [D_A1]: CASE_A, [D_A2]: CASE_A, [D_B]: CASE_B } });
const ROWS = [{ nBundledetailid: D_A1, cFilename: 'a.pdf', originalPath: 'doc/caseA/a.pdf', isLoaded: false, cIsindex: false }];
const db = { rowQuery: world.rowQuery, executeRef: jest.fn(async () => ({ success: true, data: [ROWS] })) };

@Module({
    controllers: [IndividualController],
    providers: [
        IndividualService,
        { provide: UtilityService, useValue: {} },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (IndividualModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to read these documents' };
const REQUIRED = { msg: -1, value: 'Document ids are required' };

describe('GET /individual/tabinfo: only an active member of every document\'s case (or a platform admin) reads it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const tabinfo = (user: string, query: Record<string, string>) =>
        request(app.getHttpServer()).get('/individual/tabinfo').query(query).set(bearer(user));
    const files = (ids: unknown) => ({ jFiles: JSON.stringify(ids) });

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
        for (const [user, ids] of [[STRANGER, [D_A1]], [INACTIVE, [D_A1]], [MEMBER, [D_B]], [MEMBER, [D_UNKNOWN]]] as const) {
            const res = await tabinfo(user, files(ids));
            expect({ user, ids, status: res.status }).toEqual({ user, ids, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            expect(JSON.stringify(res.body)).not.toContain('doc/case');
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('one foreign document in the list refuses the whole request', async () => {
        const res = await tabinfo(MEMBER, files([D_A1, D_B]));
        expect(res.status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves an active member of the documents\' case, with the same SP arguments as before (array or one JSON string)', async () => {
        let res = await tabinfo(MEMBER, files([D_A1, D_A2]));
        expect(res.status).toBe(200);
        expect(res.body).toEqual(ROWS);
        expect(db.executeRef.mock.calls).toEqual([['individual_tabs', { jFiles: JSON.stringify([D_A1, D_A2]), nMasterid: MEMBER }]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
        res = await tabinfo(MEMBER, { jFiles: JSON.stringify(D_A1) });
        expect(res.status).toBe(200);
        expect(world.lookups()).toEqual([['document', MEMBER, [D_A1, D_A2]], ['document', MEMBER, [D_A1]]]);
    });

    it('an empty list names no document: the SP answers it as before, nothing looked up', async () => {
        expect((await tabinfo(MEMBER, files([]))).status).toBe(200);
        expect(world.lookups()).toEqual([]);
        expect(db.executeRef).toHaveBeenCalledTimes(1);
    });

    it('refuses an ended member with the access-limit 403 and runs no SP', async () => {
        const res = await tabinfo(ENDED, files([D_A1]));
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves a platform admin for documents of any case, the access limit not asked', async () => {
        expect((await tabinfo(ADMIN, files([D_A1, D_B]))).status).toBe(200);
        expect(db.executeRef).toHaveBeenCalledTimes(1);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed list and looks nothing up', async () => {
        for (const jFiles of ['not json', '{}', '[1,2]', JSON.stringify([D_A1, 'abc']), JSON.stringify(['00000000-0000-0000-0000-000000000000']), JSON.stringify([[D_A1]])]) {
            const res = await tabinfo(MEMBER, { jFiles });
            expect({ jFiles, status: res.status }).toEqual({ jFiles, status: 400 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REQUIRED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and runs no SP', async () => {
        world.failNext();
        const res = await tabinfo(MEMBER, files([D_A1]));
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect((await tabinfo(STRANGER, { ...files([D_A1]), nMasterid: MEMBER })).status).toBe(403);
        expect((await tabinfo(MEMBER, { ...files([D_A1]), nMasterid: STRANGER })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([['individual_tabs', { jFiles: JSON.stringify([D_A1]), nMasterid: MEMBER }]]);
        expect(world.lookups()).toEqual([['document', STRANGER, [D_A1]], ['document', MEMBER, [D_A1]]]);
    });
});
