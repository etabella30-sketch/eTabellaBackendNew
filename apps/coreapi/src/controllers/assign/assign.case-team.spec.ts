import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { CASE_OBJECTS_ACCESS_SQL, DOCUMENT_SESSION_ASSIGNED_SQL, TASKS_OWNED_SQL } from '@app/permissions';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { WORK } from '@app/global/utility/module-permission/workspace-keys';
import {
    ADMIN, bearer, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { BundleCreationModule } from '../../modules/bundle/bundle-creation.module';
import { AssignService } from '../../services/assign/assign.service';
import { AssignController } from './assign.controller';

/*
 * Task 26 (C1, audit §3.2): the assign routes read and write the CALLER'S OWN document rows (BDContacts / BDTags with
 * nUserid = nMasterid; et_assign_task_list: tasks the caller owns or is TaskShared on) for any document id they are
 * given, in any case. Now each document needs a platform admin, an ACTIVE member of its case, or (the rows being the
 * caller's own) a caller assigned to a session of that case (DOCUMENT_SESSION_ASSIGNED_SQL); then the access limit of
 * those cases. Reads (viewcontact, viewtag, viewTask) drop the documents that fail (none left: [], no SP); viewTask
 * keeps, for a document kept by the assignment alone, only the tasks the caller OWNS (TASKS_OWNED_SQL), not those
 * merely shared with them. Writes (assignContact, assigntag, unassigncontact, unassigntag) are all or nothing: 403
 * before any SP. Harness: BundleCreationModule's JwtMiddleware wiring, the real controller and service, main.ts' pipe
 * and filter; Redis, the database and the gate are stand-ins.
 */

const D_A = 'd0000000-0000-4000-8000-0000000000a1'; // CASE_A
const D_B = 'd0000000-0000-4000-8000-0000000000b1'; // CASE_B
const DOC_CASE: Record<string, string> = { [D_A]: CASE_A, [D_B]: CASE_B };
/** The cases each person holds an RSessionDetail row in. */
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };

const T_OWN = 'e0000000-0000-4000-8000-0000000000a1'; // linked to D_A, owner CASE_ADMIN_B
const T_SHARED = 'e0000000-0000-4000-8000-0000000000a2'; // linked to D_A, owner MEMBER, TaskShared with CASE_ADMIN_B
const T_B = 'e0000000-0000-4000-8000-0000000000b1'; // linked to D_B, owner STRANGER
const TASK_OWNER: Record<string, string> = { [T_OWN]: CASE_ADMIN_B, [T_SHARED]: MEMBER, [T_B]: STRANGER };
const TASKS_OF: Record<string, string[]> = { [D_A]: [T_OWN, T_SHARED], [D_B]: [T_B] };

const CONTACT = 'f0000000-0000-4000-8000-000000000001';
const TAG = 'f0000000-0000-4000-8000-000000000002';
const REFUSED = { msg: -1, value: 'You are not permitted to change these documents' };
const FAILED = { msg: -1, value: 'Fatch failed' };

const world = caseObjectWorld({ document: DOC_CASE });
let failNextOwn = false;
let failOwnedTasks = false;
/** Workspace card (2026-12-13): the old codes denied and switched on for the caller (View tasks = TS). */
let deniedCodes: string[] = [];
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    // Workspace card key check (WorkspaceCardMiddleware on AssignController): the document's case, membership.
    if (sql.includes('unnest($1::uuid[])') && sql.includes('"BundleDetail"')) {
        return { success: true, data: [...new Set((params[0] as string[]).map((id) => DOC_CASE[id]).filter(Boolean))].map((nCaseid) => ({ nCaseid })) };
    }
    if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: true }] };
    if (sql === DOCUMENT_SESSION_ASSIGNED_SQL || sql === TASKS_OWNED_SQL) {
        if (failNextOwn) { failNextOwn = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
        const [user, ids] = params as [string, string[]];
        if (sql === TASKS_OWNED_SQL && failOwnedTasks) { failOwnedTasks = false; throw new Error('connect ECONNREFUSED select * from secret_table'); }
        if (sql === TASKS_OWNED_SQL) return { success: true, data: ids.filter((t) => TASK_OWNER[t] === user).map((nTaskid) => ({ nTaskid })) };
        return {
            success: true,
            data: ids.filter((id) => DOC_CASE[id]).map((id) => ({ nRefid: id, nCaseid: DOC_CASE[id], bOwnerAssigned: (ASSIGNED[user] ?? []).includes(DOC_CASE[id]) })),
        };
    }
    return world.rowQuery(sql, params);
});
const executeRef = jest.fn(async (name: string, params: any): Promise<any> => {
    if (name === 'pm_get_user_permission') return { success: true, data: [[{ jPermission: deniedCodes, jEnforced: deniedCodes }]] };
    if (name === 'assign_task_list') {
        const docs: string[] = JSON.parse(params.jBDids);
        return { success: true, data: [docs.flatMap((d) => (TASKS_OF[d] ?? []).map((nTaskid) => ({ nTaskid, cSubject: `task ${nTaskid}` })))] };
    }
    if (name === 'assign_contact_list') return { success: true, data: [[{ nContactid: CONTACT, cFname: 'secret' }]] };
    if (name === 'assign_tag_list') return { success: true, data: [[{ nTagid: TAG, cTag: 'secret' }]] };
    if (['assign_contact', 'assign_tag'].includes(name)) return { success: true, data: [[{ msg: 1, value: 'Assinged' }]] };
    if (['unassign_contact', 'unassign_tag'].includes(name)) return { success: true, data: [[{ msg: 1, value: 'Unassinged' }]] };
    throw new Error(`unexpected SP ${name}`);
});
const db = { rowQuery, executeRef };
const spCalls = (sp: string) => executeRef.mock.calls.filter(([name]) => name === sp);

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

/** Read route, its SP, the body an allowed caller gets. */
const LIST_READS = [
    ['viewcontact', 'assign_contact_list', [{ nContactid: CONTACT, cFname: 'secret' }]],
    ['viewtag', 'assign_tag_list', [{ nTagid: TAG, cTag: 'secret' }]],
] as const;
/** Write route, its SP, how it names the documents. */
const WRITES = [
    ['assignContact', 'assign_contact', (ids: unknown[]) => ({ nContactid: CONTACT, jFiles: JSON.stringify(ids) })],
    ['assigntag', 'assign_tag', (ids: unknown[]) => ({ nTagid: TAG, jFiles: JSON.stringify(ids) })],
    ['unassigncontact', 'unassign_contact', (ids: unknown[]) => ({ nContactid: CONTACT, jBDids: ids })],
    ['unassigntag', 'unassign_tag', (ids: unknown[]) => ({ nTagid: TAG, jBDids: ids })],
] as const;

describe('coreapi assign/* reads and writes follow the documents\' case team (Task 26, C1)', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const read = (route: string, user: string, ids: unknown[], extra: Record<string, string> = {}) =>
        request(app.getHttpServer()).get(`/assign/${route}`)
            .query({ jBDids: JSON.stringify(ids), ...(route === 'viewTask' ? { cTasktype: 'F' } : {}), ...extra }).set(bearer(user));
    const write = (route: string, user: string, body: Record<string, unknown>) =>
        request(app.getHttpServer()).post(`/assign/${route}`).send(body).set(bearer(user));
    const detail = (res: request.Response) => JSON.parse(res.body.detailedError);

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
        rowQuery.mockClear();
        executeRef.mockClear();
        world.gate.check.mockClear();
        failNextOwn = false;
        failOwnedTasks = false;
        deniedCodes = [];
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });
    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });

    describe.each(LIST_READS)('GET assign/%s', (route, sp, served) => {
        it('serves an active member, after the access limit of the documents\' case', async () => {
            const res = await read(route, MEMBER, [D_A]);
            expect(res.body).toEqual(served);
            expect(spCalls(sp).map(([, p]) => JSON.parse(p.jBDids))).toEqual([[D_A]]);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
        });

        it('drops the documents of a case the caller left / was never on / is inactive in; none left: [], no SP', async () => {
            for (const user of [STRANGER, INACTIVE]) {
                const res = await read(route, user, [D_A]);
                expect(res.body).toEqual([]);
            }
            expect(spCalls(sp)).toEqual([]);
        });

        it('mixed ids: only the documents the caller may read reach the SP', async () => {
            await read(route, STRANGER, [D_A, D_B]);
            expect(spCalls(sp).map(([, p]) => JSON.parse(p.jBDids))).toEqual([[D_B]]);
        });

        it('serves a caller assigned to a session of the document\'s case (their own rows), after the access limit', async () => {
            const res = await read(route, CASE_ADMIN_B, [D_A]);
            expect(res.body).toEqual(served);
            expect(rowQuery).toHaveBeenCalledWith(DOCUMENT_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, [D_A]]);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
        });

        it('serves a platform admin, the access limit not asked', async () => {
            expect((await read(route, ADMIN, [D_A, D_B])).body).toEqual(served);
            expect(world.gate.check).not.toHaveBeenCalled();
        });

        it('an ended member gets 403 case_access_ended with the switch on (no SP) and is served with it off', async () => {
            const res = await read(route, ENDED, [D_A]);
            expect(res.status).toBe(403);
            expect(detail(res)).toMatchObject({ cCode: 'case_access_ended' });
            expect(spCalls(sp)).toEqual([]);
            process.env.CASE_ACCESS_ENFORCE = 'false';
            expect((await read(route, ENDED, [D_A])).body).toEqual(served);
        });

        it('uses the token user, never the nMasterid the query carries', async () => {
            const res = await read(route, STRANGER, [D_A], { nMasterid: MEMBER });
            expect(res.body).toEqual([]);
            expect(rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.document, [STRANGER, [D_A]]);
            expect(rowQuery).not.toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.document, [MEMBER, expect.anything()]);
        });

        it('a failed look-up serves nothing: the route\'s failure body, no SP; malformed ids the same, nothing looked up', async () => {
            world.failNext();
            expect((await read(route, MEMBER, [D_A])).body).toEqual(FAILED);
            failNextOwn = true;
            expect((await read(route, CASE_ADMIN_B, [D_A])).body).toEqual(FAILED);
            rowQuery.mockClear();
            const bad = await request(app.getHttpServer()).get(`/assign/${route}`).query({ jBDids: 'not json' }).set(bearer(MEMBER));
            expect(bad.body).toEqual(FAILED);
            expect(rowQuery).not.toHaveBeenCalled();
            expect(spCalls(sp)).toEqual([]);
        });
    });

    describe('GET assign/viewTask', () => {
        const taskIds = (res: request.Response) => (res.body as any[]).map((t) => t.nTaskid).sort();

        it('an active member gets every task of the document, as before', async () => {
            expect(taskIds(await read('viewTask', MEMBER, [D_A]))).toEqual([T_OWN, T_SHARED].sort());
        });

        it('a caller kept by the session assignment alone gets only the tasks they OWN (a task merely shared with them is dropped)', async () => {
            const res = await read('viewTask', CASE_ADMIN_B, [D_A]);
            expect(taskIds(res)).toEqual([T_OWN]);
            expect(rowQuery).toHaveBeenCalledWith(TASKS_OWNED_SQL, [CASE_ADMIN_B, [T_OWN, T_SHARED]]);
        });

        it('a member of one document\'s case, assigned in the other\'s: all tasks of the first, own tasks of the second, no duplicates', async () => {
            const res = await read('viewTask', CASE_ADMIN_B, [D_A, D_B]);
            expect(taskIds(res)).toEqual([T_B, T_OWN].sort());
        });

        it('a stranger gets []; an ended member 403; a failed owned-task look-up the failure body', async () => {
            expect((await read('viewTask', INACTIVE, [D_A])).body).toEqual([]);
            expect((await read('viewTask', ENDED, [D_A])).status).toBe(403);
            failOwnedTasks = true;
            expect((await read('viewTask', CASE_ADMIN_B, [D_A])).body).toEqual(FAILED);
        });

        it('Workspace card: View tasks (TS) denied and switched on refuses with its key before the SP; denied alone does not', async () => {
            deniedCodes = ['TS'];
            const res = await read('viewTask', MEMBER, [D_A]);
            expect(res.status).toBe(403);
            expect(JSON.stringify(res.body)).toContain(WORK.VIEW_TASKS);
            expect(spCalls('assign_task_list')).toEqual([]);
        });
    });

    describe.each(WRITES)('POST assign/%s', (route, sp, names) => {
        it('an active member: the SP runs as before, after the access limit', async () => {
            const res = await write(route, MEMBER, names([D_A]));
            expect(res.status).toBe(201);
            expect(spCalls(sp)).toHaveLength(1);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
        });

        it('refuses a caller not on (or inactive in) the case, and a list with one foreign document: 403 before any SP', async () => {
            for (const [user, ids] of [[STRANGER, [D_A]], [INACTIVE, [D_A]], [STRANGER, [D_B, D_A]]] as const) {
                const res = await write(route, user, names([...ids]));
                expect({ user, status: res.status }).toEqual({ user, status: 403 });
                expect(detail(res)).toEqual(REFUSED);
            }
            expect(spCalls(sp)).toEqual([]);
        });

        it('a caller assigned to a session of the document\'s case changes their own rows, after the access limit', async () => {
            expect((await write(route, CASE_ADMIN_B, names([D_A]))).status).toBe(201);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
            expect(spCalls(sp)).toHaveLength(1);
        });

        it('a platform admin passes, the access limit not asked', async () => {
            expect((await write(route, ADMIN, names([D_A, D_B]))).status).toBe(201);
            expect(world.gate.check).not.toHaveBeenCalled();
        });

        it('an ended member gets 403 case_access_ended with the switch on (no SP), and passes with it off', async () => {
            const res = await write(route, ENDED, names([D_A]));
            expect(res.status).toBe(403);
            expect(detail(res)).toMatchObject({ cCode: 'case_access_ended' });
            expect(spCalls(sp)).toEqual([]);
            process.env.CASE_ACCESS_ENFORCE = 'false';
            expect((await write(route, ENDED, names([D_A]))).status).toBe(201);
        });

        it('uses the token user, never the nMasterid the body carries', async () => {
            const res = await write(route, STRANGER, { ...names([D_A]), nMasterid: MEMBER });
            expect(res.status).toBe(403);
            expect(rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.document, [STRANGER, [D_A]]);
            expect(spCalls(sp)).toEqual([]);
        });

        it('a failed look-up writes nothing (500, fixed text); an empty or malformed list is refused without a look-up', async () => {
            world.failNext();
            const res = await write(route, MEMBER, names([D_A]));
            expect(res.status).toBe(500);
            expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table/);
            rowQuery.mockClear();
            expect((await write(route, MEMBER, names([]))).status).toBe(403);
            expect((await write(route, MEMBER, names(['x']))).status).toBe(403);
            expect(rowQuery).not.toHaveBeenCalled();
            expect(spCalls(sp)).toEqual([]);
        });
    });
});
