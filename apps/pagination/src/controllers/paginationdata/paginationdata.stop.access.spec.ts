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
    ADMIN, bearer, CASE_A, CASE_ADMIN, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, ENDED_CASE_ADMIN, INACTIVE, INACTIVE_CASE_ADMIN,
    jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { PaginationdataModule } from '../../modules/paginationdata/paginationdata.module';
import { PaginateService } from '../../services/paginate/paginate.service';
import { PaginationdataService } from '../../services/paginationdata/paginationdata.service';
import { UtilityService } from '../../utility/utility.service';
import { PaginationdataController } from './paginationdata.controller';

/*
 * POST /paginationdata/stoppagination (pagination app) calls PaginateService.update_final(nPtaskid, nMasterid, 'S'):
 * public.et_pagination_update_progress (isStop) marks the job and its queued children stopped (Paginationtask
 * cStatus 'S', dStopDt, nStopby), clears BDAttributes.cIsPaginate / nPtaskid of its documents, and the service tells
 * the case's admins; the in-memory job is flagged to stop. All by nPtaskid alone. Harness: PaginationdataModule's own
 * middleware wiring (JwtMiddleware on the controller), the real controller and data service, main.ts' pipe and filter;
 * Redis, the database, the queue, PaginateService and the access-limit gate are stand-ins.
 * Rule, Task 19: a platform admin or an active member of the job's case (Paginationtask.nCaseid); then the access limit.
 * Task 21 (owner 2026-12-05) narrows "active member" to a Case Admin of the job's case: an active TeamRelation row of
 * that case holding the Case Admin role (CASE_OBJECTS_CASE_ADMIN_SQL.paginationTask). An ordinary member is refused.
 */

const P_A = 'a1000000-0000-4000-8000-00000000000a'; // a pagination job of CASE_A
const P_B = 'a1000000-0000-4000-8000-00000000000b';
const P_NONE = 'a1000000-0000-4000-8000-00000000000e'; // a job with no case
const P_UNKNOWN = 'a1000000-0000-4000-8000-00000000000f';

const world = caseObjectWorld({ paginationTask: { [P_A]: CASE_A, [P_B]: CASE_B, [P_NONE]: null } });
const db = { rowQuery: world.rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{}]] })) };
const running = () => [{ nPtaskid: P_A, isProcess: true }, { nPtaskid: P_B, isProcess: true }];
const paginate = { update_final: jest.fn(), paginationProcess: running() };

@Module({
    controllers: [PaginationdataController],
    providers: [
        PaginationdataService,
        { provide: PaginateService, useValue: paginate },
        { provide: UtilityService, useValue: {} },
        { provide: LogService, useValue: { info: jest.fn(), error: jest.fn() } },
        { provide: getQueueToken('pagination-queue'), useValue: { on: jest.fn() } },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (PaginationdataModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to stop this pagination' };

describe('POST /paginationdata/stoppagination: only a Case Admin of the job\'s case (or a platform admin) stops it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const stop = (user: string, body: Record<string, unknown>) =>
        request(app.getHttpServer()).post('/paginationdata/stoppagination').set(bearer(user)).send(body);
    const stopped = () => paginate.paginationProcess.filter((e: any) => e.isProcess === false).map((e: any) => e.nPtaskid);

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
        paginate.paginationProcess = running();
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });

    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });

    it('refuses a member of another case, an inactive team row, an unknown job and a job with no case: 403, nothing stopped', async () => {
        for (const [user, nPtaskid] of [[STRANGER, P_A], [INACTIVE, P_A], [MEMBER, P_B], [MEMBER, P_UNKNOWN], [MEMBER, P_NONE]]) {
            const res = await stop(user, { nPtaskid });
            expect({ user, nPtaskid, status: res.status }).toEqual({ user, nPtaskid, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(paginate.update_final).not.toHaveBeenCalled();
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(stopped()).toEqual([]);
    });

    it('Task 21: refuses an ordinary active member of the job\'s case: 403 in the route\'s shape, nothing stopped or written', async () => {
        const res = await stop(MEMBER, { nPtaskid: P_A });
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        expect(paginate.update_final).not.toHaveBeenCalled();
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(stopped()).toEqual([]);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('Task 21: refuses a Case Admin of another case, and an inactive Case Admin row of this one', async () => {
        for (const user of [CASE_ADMIN_B, INACTIVE_CASE_ADMIN]) {
            const res = await stop(user, { nPtaskid: P_A });
            expect({ user, status: res.status }).toEqual({ user, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(paginate.update_final).not.toHaveBeenCalled();
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(stopped()).toEqual([]);
    });

    it('stops the job for a Case Admin of its case, with the same arguments as before', async () => {
        const res = await stop(CASE_ADMIN, { nPtaskid: P_A });
        expect(res.status).toBe(201);
        expect(res.body).toEqual({ msg: 1, value: 'File Pagination in process' });
        expect(paginate.update_final.mock.calls).toEqual([[P_A, CASE_ADMIN, 'S']]);
        expect(stopped()).toEqual([P_A]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN, isAdmin: false }, [{ nCaseid: CASE_A }]);
        expect(world.lookups()).toEqual([['paginationTask (Case Admin)', CASE_ADMIN, [P_A]]]);
    });

    it('refuses an ended Case Admin with the access-limit 403, and an ended plain member with the route\'s 403; stops nothing', async () => {
        const res = await stop(ENDED_CASE_ADMIN, { nPtaskid: P_A });
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        const member = await stop(ENDED, { nPtaskid: P_A });
        expect(member.status).toBe(403);
        expect(JSON.parse(member.body.detailedError)).toEqual(REFUSED);
        expect(paginate.update_final).not.toHaveBeenCalled();
        expect(stopped()).toEqual([]);
    });

    it('stops any case\'s job for a platform admin, without asking the access-limit gate', async () => {
        for (const nPtaskid of [P_A, P_B]) expect((await stop(ADMIN, { nPtaskid })).status).toBe(201);
        expect(paginate.update_final.mock.calls).toEqual([[P_A, ADMIN, 'S'], [P_B, ADMIN, 'S']]);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed, nil or missing job id, and looks nothing up', async () => {
        for (const nPtaskid of ['not-a-uuid', '00000000-0000-0000-0000-000000000000', undefined, null]) {
            const res = await stop(MEMBER, { nPtaskid });
            expect({ nPtaskid, status: res.status }).toEqual({ nPtaskid, status: 400 });
        }
        expect(paginate.update_final).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and stops nothing', async () => {
        world.failNext();
        const res = await stop(MEMBER, { nPtaskid: P_A });
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(paginate.update_final).not.toHaveBeenCalled();
    });

    it('Task 21: a failed look-up for a Case Admin is the same 500, and stops nothing', async () => {
        world.failNext();
        const res = await stop(CASE_ADMIN, { nPtaskid: P_A });
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(paginate.update_final).not.toHaveBeenCalled();
        expect(stopped()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries', async () => {
        expect((await stop(MEMBER, { nPtaskid: P_A, nMasterid: CASE_ADMIN })).status).toBe(403);
        expect(paginate.update_final).not.toHaveBeenCalled();
        expect((await stop(CASE_ADMIN, { nPtaskid: P_A, nMasterid: MEMBER })).status).toBe(201);
        expect(paginate.update_final.mock.calls).toEqual([[P_A, CASE_ADMIN, 'S']]);
        expect(world.lookups()).toEqual([['paginationTask (Case Admin)', MEMBER, [P_A]], ['paginationTask (Case Admin)', CASE_ADMIN, [P_A]]]);
    });
});
