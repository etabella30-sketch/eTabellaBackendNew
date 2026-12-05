import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { getQueueToken } from '@nestjs/bull';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { LogService } from '@app/global/utility/log/log.service';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { BatchModule } from '../../modules/batch/batch.module';
import { BatchService } from '../../services/batch/batch.service';
import { UtilityService } from '../../utility/utility.service';
import { BatchController } from './batch.controller';

/*
 * GET /batch/getbatchlogdetail (batchfile; indexapi mounts the same BatchModule) hands nBlogid to
 * public.et_batchfile_log_detail, which answers the batch log's rows (document ids and the columns each changed) by
 * the id alone, in whatever case the log is. Proof is this spec only: no batchfile or indexapi runs on the stack.
 * Harness: BatchModule's own wiring (JwtMiddleware on BatchController), the real controller and service, the apps'
 * main.ts pipe and filter; Redis, the database, the queue and the access-limit gate are stand-ins. Rule: a platform
 * admin or an active member of the log's case (Batchlog.nCaseid, CASE_OBJECTS_ACCESS_SQL.batchLog), access not ended.
 */

const L_A = 'b1000000-0000-4000-8000-0000000000a1';
const L_B = 'b1000000-0000-4000-8000-0000000000b1';
const L_NONE = 'b1000000-0000-4000-8000-0000000000e1'; // a log with no case
const L_UNKNOWN = 'b1000000-0000-4000-8000-0000000000ff';

const world = caseObjectWorld({ batchLog: { [L_A]: CASE_A, [L_B]: CASE_B, [L_NONE]: null } });
const ROWS = [[{ nBlogid: L_A, nBundledetailid: 'd0000000-0000-4000-8000-0000000000a1', changecol: 'cTab', dynamicColumns: '"cTab"' }]];
const db = { rowQuery: world.rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: ROWS })) };

@Module({
    controllers: [BatchController],
    providers: [
        BatchService,
        { provide: UtilityService, useValue: {} },
        { provide: LogService, useValue: {} },
        { provide: getQueueToken('batchfile-download'), useValue: {} },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (BatchModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to read this batch log' };
const REQUIRED = { msg: -1, value: 'A batch log id is required' };

describe('GET /batch/getbatchlogdetail: only an active member of the log\'s case (or a platform admin) reads it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const detail = (user: string, query: Record<string, string>) =>
        request(app.getHttpServer()).get('/batch/getbatchlogdetail').query(query).set(bearer(user));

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

    it('refuses a member of another case, an inactive team row, an unknown and a caseless log: 403, the SP not called', async () => {
        for (const [user, nBlogid] of [[STRANGER, L_A], [INACTIVE, L_A], [MEMBER, L_B], [MEMBER, L_UNKNOWN], [MEMBER, L_NONE]] as const) {
            const res = await detail(user, { nBlogid });
            expect({ user, nBlogid, status: res.status }).toEqual({ user, nBlogid, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves an active member of the log\'s case, with the same SP arguments as before', async () => {
        const res = await detail(MEMBER, { nBlogid: L_A });
        expect(res.status).toBe(200);
        expect(res.body).toEqual(ROWS);
        expect(db.executeRef.mock.calls).toEqual([['batchfile_log_detail', { nBlogid: L_A, nMasterid: MEMBER, ref: 3 }]]);
        expect(world.lookups()).toEqual([['batchLog', MEMBER, [L_A]]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses an ended member with the access-limit 403 and runs no SP', async () => {
        const res = await detail(ENDED, { nBlogid: L_A });
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves a platform admin in any case, the access limit not asked', async () => {
        expect((await detail(ADMIN, { nBlogid: L_B })).status).toBe(200);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a missing or empty log id and looks nothing up', async () => {
        for (const query of [{}, { nBlogid: '' }, { nBlogid: '0' }]) {
            const res = await detail(MEMBER, query);
            expect({ query, status: res.status }).toEqual({ query, status: 400 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REQUIRED);
        }
        expect((await detail(MEMBER, { nBlogid: 'abc' })).status).toBe(400); // the DTO's IsUUID
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and runs no SP', async () => {
        world.failNext();
        const res = await detail(MEMBER, { nBlogid: L_A });
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect((await detail(STRANGER, { nBlogid: L_A, nMasterid: MEMBER })).status).toBe(403);
        expect((await detail(MEMBER, { nBlogid: L_A, nMasterid: STRANGER })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([['batchfile_log_detail', { nBlogid: L_A, nMasterid: MEMBER, ref: 3 }]]);
    });
});
