import { INestApplication, Logger, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { CASE_ACCESS_ADMIN_SQL } from '@app/global/case-access';
import {
  ADMIN, bearer, BROWSERS, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { RealtimeAuthMiddleware } from '../../middleware/realtime-auth.middleware';
import { ExportService } from '../../services/export/export.service';
import { FactService } from '../../services/fact/fact.service';
import { IssueService } from '../../services/issue/issue.service';
import { ISSUE_DETAIL_SCOPE_SQL } from '../../services/session/session-access-gate';
import { UtilityService } from '../../services/utility/utility.service';
import { IssueController } from './issue.controller';

/*
 * Task 20 Addendum 12-14, the transcript mark writes through the real HTTP stack (RealtimeAuthMiddleware, the global
 * ValidationPipe with realtime-server's options, the real DTOs, IssueController and IssueService; only the database is
 * mocked, the way Postgres would answer for this world):
 *  - 12. POST issue/insertIssueDetail (public.et_realtime_handle_issue_detail 'I') inserts an RIssueDetail row with the
 *    body's nCaseid and nSessionid, and RIssueMapid rows from cIidStr. Before: any token user, into any case / session.
 *    Now: the session must be a live (not deleted) session of that case, admins included; the caller an active member
 *    of the case (TeamRelation cStatus 'A') or assigned to the session (RSessionDetail, as SESSION_ACCESS_SQL), whose
 *    access has not ended, or a platform admin.
 *  - 13. Both branches: nLID and every cIidStr nIid must be issues of the mark's case (one foreign id refuses all).
 *  - 14. PUT issue/updateIssueDetail: 'U' writes the body's nCaseid / nSessionid (NULL when absent), so both are
 *    required (400) before any look-up.
 */

const ASSIGNED = '77777777-7777-4777-8777-777777777777'; // assigned to SES only, on no team
BROWSERS[ASSIGNED] = { id: 'browser-assigned', a: false };

const I_A = 'd1000000-0000-4000-8000-00000000000a';
const I_A2 = 'd1000000-0000-4000-8000-0000000000a2';
const I_B = 'd1000000-0000-4000-8000-00000000000b';
const I_UNKNOWN = 'd1000000-0000-4000-8000-00000000000f';
const SES = 'd4000000-0000-4000-8000-00000000000a';
const SES_A2 = 'd4000000-0000-4000-8000-0000000000a2';
const SES_DEL = 'd4000000-0000-4000-8000-0000000000de';
const SES_B = 'd4000000-0000-4000-8000-00000000000b';
const SES_UNKNOWN = 'd4000000-0000-4000-8000-00000000000f';
const M_MINE = 'd3000000-0000-4000-8000-00000000000a';
const M_B = 'd3000000-0000-4000-8000-00000000000b';
const NIL = '00000000-0000-0000-0000-000000000000';

const SESSIONS: Record<string, { nCaseid: string; deleted: boolean; assigned: string[] }> = {
  [SES]: { nCaseid: CASE_A, deleted: false, assigned: [ASSIGNED, ENDED] },
  [SES_A2]: { nCaseid: CASE_A, deleted: false, assigned: [] },
  [SES_DEL]: { nCaseid: CASE_A, deleted: true, assigned: [MEMBER, ASSIGNED] },
  [SES_B]: { nCaseid: CASE_B, deleted: false, assigned: [] },
};
/** TeamRelation of the shared world (case-object-world.ts): [case, cStatus, access ended]. */
const TEAM: Record<string, [string, string, boolean]> = {
  [MEMBER]: [CASE_A, 'A', false], [ENDED]: [CASE_A, 'A', true], [INACTIVE]: [CASE_A, 'I', false], [STRANGER]: [CASE_B, 'A', false],
};
const MARKS: Record<string, { nOwner: string; nCaseid: string; nSesid: string; bOwnerOpen: boolean }> = {
  [M_MINE]: { nOwner: MEMBER, nCaseid: CASE_A, nSesid: SES, bOwnerOpen: true },
  [M_B]: { nOwner: STRANGER, nCaseid: CASE_B, nSesid: SES_B, bOwnerOpen: true },
};

const world = caseObjectWorld({ issue: { [I_A]: CASE_A, [I_A2]: CASE_A, [I_B]: CASE_B } });

/** The insert target look-up: identified by what it reads, so this spec does not depend on the constant's name. */
const isTargetLookup = (sql: string, params: any[]) =>
  Array.isArray(params) && params.length === 3 && /"RSessionMaster"/.test(sql) && /"RSessionDetail"/.test(sql) && /"TeamRelation"/.test(sql);

let failTarget = false;
let failMark = false;
const targetLookups: unknown[][] = [];
const markLookups: unknown[] = [];
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
  if (isTargetLookup(sql, params)) {
    targetLookups.push(params);
    if (failTarget) { failTarget = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
    const [user, nCaseid, nSesid] = params.map((p) => String(p).toLowerCase());
    const session = SESSIONS[nSesid];
    if (!session || session.deleted || session.nCaseid !== nCaseid) return { success: true, data: [] };
    const team = TEAM[user];
    const onTeam = !!team && team[0] === nCaseid;
    return {
      success: true,
      data: [{
        bAdmin: user === ADMIN,
        bPath: (onTeam && team[1] === 'A') || session.assigned.includes(user),
        bEnded: onTeam && team[2],
      }],
    };
  }
  if (sql === ISSUE_DETAIL_SCOPE_SQL) {
    markLookups.push(params[0]);
    if (failMark) { failMark = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
    const mark = MARKS[params[0]];
    return { success: true, data: mark ? [mark] : [] };
  }
  if (sql === CASE_ACCESS_ADMIN_SQL) return { success: true, data: [{ bAdmin: params[0] === ADMIN }] };
  return world.rowQuery(sql, params);
});
const db = { rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1, message: 'Done' }]] })) };

@Module({
  controllers: [IssueController],
  providers: [
    IssueService,
    FactService,
    { provide: UtilityService, useValue: {} },
    { provide: ExportService, useValue: {} },
    { provide: DbService, useValue: db },
    { provide: RedisDbService, useValue: world.rds },
    { provide: ConfigService, useValue: jwtConfig },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(RealtimeAuthMiddleware).forRoutes(IssueController);
  }
}

const textOf = (res: request.Response) => (typeof res.body?.detailedError === 'string' ? JSON.parse(res.body.detailedError).message : undefined);
const NO_DB_TEXT = /ECONNREFUSED|secret_table|select|et_realtime|realtime_/i;
const ADD = 'You are not permitted to add a mark to this session';
const LINK = 'You are not permitted to link this mark to issues of another case';
const PLACE = 'A case and a session are required';
const BAD_ISSUES = 'Malformed issue id';
const FAILED = 'Could not check access to this case';

const detail = (more: Record<string, unknown> = {}) =>
  ({ cONote: 'o', cNote: 'n', cIidStr: [], nLID: I_A, cPageno: '1', jCordinates: [], cTranscript: 'Y', ...more });
const maps = (...ids: unknown[]) => ids.map((nIid) => ({ nIid, nRelid: 1, nImpactid: 1 }));

describe('realtime transcript mark writes: only into a live session of the case, by its team or its session users, linked to issues of that case', () => {
  let app: INestApplication;
  const writes = () => db.executeRef.mock.calls;
  const issueLookups = () => world.lookups();

  beforeAll(async () => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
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
    db.executeRef.mockClear();
    rowQuery.mockClear();
    world.rowQuery.mockClear();
    targetLookups.length = 0;
    markLookups.length = 0;
    failTarget = false;
    failMark = false;
  });

  describe('POST issue/insertIssueDetail (Addendum 12)', () => {
    const insert = (user: string, body: Record<string, unknown>) =>
      request(app.getHttpServer()).post('/issue/insertIssueDetail').set(bearer(user)).send(detail(body));
    const args = (user: string, body: Record<string, unknown>) => ({ ...detail(body), cPermission: 'I', nUserid: user });

    it('the target look-up is one statement over the session rule: live session of the case, active team row or session assignment, the ended test', () => {
      const { MARK_INSERT_TARGET_SQL } = jest.requireActual('../../services/session/session-access-gate');
      expect(typeof MARK_INSERT_TARGET_SQL).toBe('string');
      expect(isTargetLookup(MARK_INSERT_TARGET_SQL, [1, 2, 3])).toBe(true);
      for (const part of ['r."dDelDt" IS NULL', 't."cStatus" = \'A\'', 'public.et_case_access_ended', '"UserMaster"', 'r."nCaseid" = $2']) {
        expect(MARK_INSERT_TARGET_SQL).toContain(part);
      }
    });

    it('refuses another case\'s member, an inactive team row, an ended member (assigned too) and a user assigned to another session: 403, nothing written', async () => {
      for (const [user, nSessionid] of [[STRANGER, SES], [INACTIVE, SES], [ENDED, SES], [ASSIGNED, SES_A2]]) {
        const res = await insert(user, { nCaseid: CASE_A, nSessionid });
        expect({ user, nSessionid, status: res.status, text: textOf(res) }).toEqual({ user, nSessionid, status: 403, text: ADD });
      }
      expect(writes()).toEqual([]);
    });

    it('inserts for an active member, a user assigned to the session and a platform admin, with the same SP arguments as before', async () => {
      const res = await insert(MEMBER, { nCaseid: CASE_A, nSessionid: SES, cIidStr: maps(I_A, I_A2) });
      expect([res.status, res.body]).toEqual([201, [{ msg: 1, message: 'Done' }]]);
      expect((await insert(ASSIGNED, { nCaseid: CASE_A.toUpperCase(), nSessionid: SES.toUpperCase() })).status).toBe(201);
      expect((await insert(ADMIN, { nCaseid: CASE_B, nSessionid: SES_B, nLID: I_B })).status).toBe(201);
      expect(writes()).toEqual([
        ['realtime_handle_issue_detail', args(MEMBER, { nCaseid: CASE_A, nSessionid: SES, cIidStr: maps(I_A, I_A2) })],
        ['realtime_handle_issue_detail', args(ASSIGNED, { nCaseid: CASE_A.toUpperCase(), nSessionid: SES.toUpperCase() })],
        ['realtime_handle_issue_detail', args(ADMIN, { nCaseid: CASE_B, nSessionid: SES_B, nLID: I_B })],
      ]);
    });

    it('the session must be a live session of that case, admins included: another case\'s, a deleted or an unknown session is 403', async () => {
      for (const [user, nCaseid, nSessionid] of [
        [MEMBER, CASE_A, SES_B], [ADMIN, CASE_A, SES_B], [MEMBER, CASE_A, SES_DEL], [ASSIGNED, CASE_A, SES_DEL],
        [ADMIN, CASE_A, SES_DEL], [ADMIN, CASE_A, SES_UNKNOWN], [STRANGER, CASE_B, SES],
      ]) {
        const res = await insert(user, { nCaseid, nSessionid, nLID: null });
        expect({ user, nCaseid, nSessionid, status: res.status, text: textOf(res) }).toEqual({ user, nCaseid, nSessionid, status: 403, text: ADD });
      }
      expect(writes()).toEqual([]);
    });

    it('answers 400 when the case or the session is missing, nil or malformed, and looks nothing up', async () => {
      for (const body of [
        { nSessionid: SES }, { nCaseid: CASE_A }, { nCaseid: 'null', nSessionid: SES }, { nCaseid: CASE_A, nSessionid: '0' },
        { nCaseid: NIL, nSessionid: SES }, { nCaseid: CASE_A, nSessionid: NIL }, { nCaseid: 'not-a-uuid', nSessionid: SES },
      ]) {
        expect([body, (await insert(MEMBER, body)).status]).toEqual([body, 400]);
      }
      const res = await insert(MEMBER, { nSessionid: SES });
      expect(textOf(res)).toBe(PLACE);
      expect(targetLookups).toEqual([]);
      expect(issueLookups()).toEqual([]);
      expect(writes()).toEqual([]);
    });

    it('links only issues of that case (Addendum 13): one foreign or unknown nLID / cIidStr id refuses the whole insert, admins included', async () => {
      for (const [user, body] of [
        [MEMBER, { nLID: I_B }],
        [MEMBER, { cIidStr: maps(I_A, I_B) }],
        [MEMBER, { nLID: I_UNKNOWN }],
        [MEMBER, { nLID: null, cIidStr: maps(I_UNKNOWN) }],
        [ADMIN, { cIidStr: maps(I_B) }],
      ] as const) {
        const res = await insert(user, { nCaseid: CASE_A, nSessionid: SES, ...body });
        expect([user, body, res.status, textOf(res)]).toEqual([user, body, 403, LINK]);
      }
      expect(issueLookups()).toEqual(expect.arrayContaining([['issue', MEMBER, [I_A, I_B]]]));
      expect(writes()).toEqual([]);
    });

    it('answers 400 for a malformed issue id (nil nLID, a cIidStr element without a UUID nIid, more than 500 elements) and looks nothing up', async () => {
      for (const body of [
        { nLID: NIL }, { cIidStr: maps('x') }, { cIidStr: maps(NIL) }, { cIidStr: [{ nRelid: 1 }] }, { cIidStr: ['text'] },
        { cIidStr: [null] }, { cIidStr: maps(...Array.from({ length: 501 }, () => I_A)) },
      ]) {
        const res = await insert(MEMBER, { nCaseid: CASE_A, nSessionid: SES, ...body });
        expect([JSON.stringify(body).slice(0, 60), res.status, textOf(res)]).toEqual([JSON.stringify(body).slice(0, 60), 400, BAD_ISSUES]);
      }
      expect(targetLookups).toEqual([]);
      expect(issueLookups()).toEqual([]);
      expect(writes()).toEqual([]);
    });

    it('a failed look-up (the target or the issues) is a 500 with no database text, nothing written', async () => {
      failTarget = true;
      const first = await insert(MEMBER, { nCaseid: CASE_A, nSessionid: SES });
      expect([first.status, textOf(first)]).toEqual([500, FAILED]);
      expect(JSON.stringify(first.body)).not.toMatch(NO_DB_TEXT);
      world.failNext();
      const second = await insert(MEMBER, { nCaseid: CASE_A, nSessionid: SES });
      expect([second.status, textOf(second)]).toEqual([500, FAILED]);
      expect(JSON.stringify(second.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries (the SP gets the token user too)', async () => {
      expect((await insert(STRANGER, { nCaseid: CASE_A, nSessionid: SES, nUserid: MEMBER })).status).toBe(403);
      expect((await insert(MEMBER, { nCaseid: CASE_A, nSessionid: SES, nUserid: STRANGER })).status).toBe(201);
      expect(targetLookups.map(([user]) => user)).toEqual([STRANGER, MEMBER]);
      expect(writes()).toEqual([['realtime_handle_issue_detail', args(MEMBER, { nCaseid: CASE_A, nSessionid: SES, nUserid: MEMBER })]]);
    });
  });

  describe('PUT issue/updateIssueDetail (Addendum 13 and 14)', () => {
    const update = (user: string, body: Record<string, unknown>) =>
      request(app.getHttpServer()).put('/issue/updateIssueDetail').set(bearer(user)).send(detail(body));
    const args = (user: string, body: Record<string, unknown>) => ({ ...detail(body), cPermission: 'U', nUserid: user });

    it('links only issues of the mark\'s own case: one foreign or unknown nLID / cIidStr id refuses the whole update, admins included', async () => {
      for (const [user, body] of [
        [MEMBER, { nIDid: M_MINE, nLID: I_B }],
        [MEMBER, { nIDid: M_MINE, cIidStr: maps(I_A, I_B) }],
        [MEMBER, { nIDid: M_MINE, nLID: I_UNKNOWN }],
        [ADMIN, { nIDid: M_B, nCaseid: CASE_B, nSessionid: SES_B, nLID: I_A }],
      ] as const) {
        const res = await update(user, { nCaseid: CASE_A, nSessionid: SES, ...body });
        expect([user, body, res.status, textOf(res)]).toEqual([user, body, 403, LINK]);
      }
      expect(writes()).toEqual([]);
    });

    it('same-case issues: the author (or a platform admin) updates with the same SP arguments as before', async () => {
      const res = await update(MEMBER, { nIDid: M_MINE, nCaseid: CASE_A, nSessionid: SES, cIidStr: maps(I_A, I_A2) });
      expect([res.status, res.body]).toEqual([200, [{ msg: 1, message: 'Done' }]]);
      expect((await update(ADMIN, { nIDid: M_B, nCaseid: CASE_B, nSessionid: SES_B, nLID: I_B, cIidStr: maps(I_B) })).status).toBe(200);
      expect(writes()).toEqual([
        ['realtime_handle_issue_detail', args(MEMBER, { nIDid: M_MINE, nCaseid: CASE_A, nSessionid: SES, cIidStr: maps(I_A, I_A2) })],
        ['realtime_handle_issue_detail', args(ADMIN, { nIDid: M_B, nCaseid: CASE_B, nSessionid: SES_B, nLID: I_B, cIidStr: maps(I_B) })],
      ]);
    });

    it('answers 400 when the case or the session is missing (the SP would write NULL and detach the mark), before any look-up', async () => {
      for (const body of [
        { nIDid: M_MINE, nSessionid: SES }, { nIDid: M_MINE, nCaseid: CASE_A }, { nIDid: M_MINE, nCaseid: CASE_A, nSessionid: 'null' },
        { nIDid: M_MINE }, { nIDid: M_B },
      ]) {
        const res = await update(MEMBER, body);
        expect([body, res.status, textOf(res)]).toEqual([body, 400, PLACE]);
      }
      expect(markLookups).toEqual([]);
      expect(writes()).toEqual([]);
    });

    it('answers 400 for a malformed issue id before any look-up; a failed issue look-up is a 500 with no database text', async () => {
      for (const body of [{ nLID: NIL }, { cIidStr: maps('x') }, { cIidStr: [{}] }]) {
        const res = await update(MEMBER, { nIDid: M_MINE, nCaseid: CASE_A, nSessionid: SES, ...body });
        expect([body, res.status, textOf(res)]).toEqual([body, 400, BAD_ISSUES]);
      }
      expect(markLookups).toEqual([]);
      world.failNext();
      const res = await update(MEMBER, { nIDid: M_MINE, nCaseid: CASE_A, nSessionid: SES });
      expect([res.status, textOf(res)]).toEqual([500, FAILED]);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });
  });
});
