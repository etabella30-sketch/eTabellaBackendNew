import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { SESSIONS_ACCESS_BATCH_SQL as REALTIME_SESSIONS_ACCESS_BATCH_SQL } from '../../../../realtime-server/src/services/session/session-access-gate';
import { UserDashboardModule } from '../../modules/user-dashboard/user-dashboard.module';
import { DASH_SESSIONS_ACCESS_SQL } from '../../services/user-dashboard/dash-sessions-access';
import { UserDashboardService } from '../../services/user-dashboard/user-dashboard.service';
import { UserDashboardController } from './user-dashboard.controller';

/*
 * GET /user-dashboard/dashinfo runs public.et_dashboard_info: cursor 1 the caller's own ticket counts per case,
 * cursor 2 EVERY live ('R') session of EVERY case (nSesid, name, case, start), cursor 3 a placeholder (Part A: a
 * member of another case got case A's live sessions). The route now keeps in cursor 2 only the sessions the caller
 * may see under realtime-server's session rule (SESSIONS_ACCESS_BATCH_SQL, the rule of session/list and the socket):
 * assigned to the session (RSessionDetail) or on its case's team (TeamRelation), access to the case not ended, the
 * session not deleted. A platform admin keeps every row, as there. Harness: UserDashboardModule's own wiring
 * (JwtMiddleware on UserDashboardController), the real controller and service, main.ts' pipe and filter; Redis and the
 * database are stand-ins.
 */

const S_A = 'f1000000-0000-4000-8000-0000000000a1'; // a live session of CASE_A
const S_A2 = 'f1000000-0000-4000-8000-0000000000a2'; // another live session of CASE_A
const S_B = 'f1000000-0000-4000-8000-0000000000b1'; // a live session of CASE_B, MEMBER assigned to it
const S_B2 = 'f1000000-0000-4000-8000-0000000000b2'; // a live session of CASE_B
const SESSION_CASE: Record<string, string> = { [S_A]: CASE_A, [S_A2]: CASE_A, [S_B]: CASE_B, [S_B2]: CASE_B };
const ASSIGNED: Record<string, string[]> = { [S_B]: [MEMBER] };
const TEAM: Record<string, string[]> = { [CASE_A]: [MEMBER, ENDED, INACTIVE], [CASE_B]: [STRANGER] }; // any cStatus
const ENDED_ON: Record<string, string[]> = { [CASE_A]: [ENDED] };

const TICKETS = [{ totaltickets: 2, nCaseid: CASE_A }];
const SESSIONS = [S_A, S_B, S_A2, S_B2].map((nSesid) => ({ nSesid, cName: `Day ${nSesid.slice(-2)}`, nCaseid: SESSION_CASE[nSesid], dStartDt: '2026-12-05T09:00:00' }));
const PLACEHOLDER = [{ msg: 1 }];

const world = caseObjectWorld({});
let failLookup = false;
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql !== DASH_SESSIONS_ACCESS_SQL) return world.rowQuery(sql, params);
    if (failLookup) { failLookup = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
    const [ids, user] = params;
    const visible = ids.filter((id: string) => {
        const nCaseid = SESSION_CASE[id];
        if (!nCaseid || ENDED_ON[nCaseid]?.includes(user)) return false;
        return !!ASSIGNED[id]?.includes(user) || !!TEAM[nCaseid]?.includes(user);
    });
    return { success: true, data: visible.map((nSesid: string) => ({ nSesid })) };
});
const executeRef = jest.fn(async (..._args: any[]): Promise<any> => ({ success: true, data: [TICKETS, SESSIONS, PLACEHOLDER] }));
const db = { rowQuery, executeRef };

@Module({
    controllers: [UserDashboardController],
    providers: [
        UserDashboardService,
        { provide: DbService, useValue: db },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: { insertLog: jest.fn(async () => undefined) } }, // LogInterceptor on caselist
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (UserDashboardModule.prototype as any).configure.call(this, consumer);
    }
}

const sessionIds = (body: any) => body[1].map((row: any) => row.nSesid);

describe('GET /user-dashboard/dashinfo: the live-session list holds only sessions the caller may see', () => {
    let app: INestApplication;
    const dashinfo = (user: string, query: Record<string, string> = {}) =>
        request(app.getHttpServer()).get('/user-dashboard/dashinfo').query(query).set(bearer(user));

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

    beforeEach(() => jest.clearAllMocks());

    it('the batch rule is realtime-server\'s SESSIONS_ACCESS_BATCH_SQL, word for word', () => {
        expect(DASH_SESSIONS_ACCESS_SQL).toBe(REALTIME_SESSIONS_ACCESS_BATCH_SQL);
    });

    it('drops the sessions of cases the caller is not on (an assigned session kept), in the SP\'s order; other cursors unchanged', async () => {
        const res = await dashinfo(MEMBER);
        expect(res.status).toBe(200);
        expect(sessionIds(res.body)).toEqual([S_A, S_B, S_A2]);
        expect(res.body[0]).toEqual(TICKETS);
        expect(res.body[2]).toEqual(PLACEHOLDER);
        expect(res.body[1][0]).toEqual(SESSIONS[0]);
        expect(executeRef.mock.calls).toEqual([['dashboard_info', { nMasterid: MEMBER, ref: 3 }]]);
        expect(rowQuery).toHaveBeenCalledWith(DASH_SESSIONS_ACCESS_SQL, [[S_A, S_B, S_A2, S_B2], MEMBER]);
    });

    it('a member of another case sees only that case\'s sessions; an ended member sees none of the ended case', async () => {
        expect(sessionIds((await dashinfo(STRANGER)).body)).toEqual([S_B, S_B2]);
        expect(sessionIds((await dashinfo(ENDED)).body)).toEqual([]);
        expect(sessionIds((await dashinfo(INACTIVE)).body)).toEqual([S_A, S_A2]); // the session rule: TeamRelation, any status
    });

    it('a platform admin keeps every row, no look-up', async () => {
        const res = await dashinfo(ADMIN);
        expect(sessionIds(res.body)).toEqual([S_A, S_B, S_A2, S_B2]);
        expect(rowQuery).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect(sessionIds((await dashinfo(STRANGER, { nMasterid: MEMBER })).body)).toEqual([S_B, S_B2]);
        expect(executeRef.mock.calls).toEqual([['dashboard_info', { nMasterid: STRANGER, ref: 3 }]]);
        expect(rowQuery).toHaveBeenCalledWith(DASH_SESSIONS_ACCESS_SQL, [expect.any(Array), STRANGER]);
    });

    it('no live session: nothing looked up, the cursors as the SP gave them', async () => {
        executeRef.mockResolvedValueOnce({ success: true, data: [TICKETS, [], PLACEHOLDER] });
        expect((await dashinfo(MEMBER)).body).toEqual([TICKETS, [], PLACEHOLDER]);
        expect(rowQuery).not.toHaveBeenCalled();
    });

    it('a failed look-up is a 500 with fixed text: no session row leaves, no database text', async () => {
        failLookup = true;
        const res = await dashinfo(MEMBER);
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to these sessions' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select|Day /i);
        rowQuery.mockResolvedValueOnce({ success: false, error: 'relation "secret_table" does not exist' });
        expect((await dashinfo(MEMBER)).status).toBe(500);
    });

    it('a failed SP keeps its old answer, no look-up', async () => {
        executeRef.mockResolvedValueOnce({ success: false, error: 'x' });
        const res = await dashinfo(MEMBER);
        expect(res.body).toMatchObject({ msg: -1, value: 'Failed to fetch' });
        expect(rowQuery).not.toHaveBeenCalled();
    });
});
