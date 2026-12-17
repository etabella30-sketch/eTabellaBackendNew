import { INestApplication, Logger, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { IssueController } from './issue.controller';
import { IssueService } from '../../services/issue/issue.service';
import { ExportService } from '../../services/export/export.service';
import { FactService } from '../../services/fact/fact.service';
import { UtilityService } from '../../services/utility/utility.service';
import { RealtimeAuthMiddleware } from '../../middleware/realtime-auth.middleware';
import { SESSION_ACCESS_SQL } from '../../events/realtime-socket-access';
import { CASE_MEMBER_SQL, ISSUE_DETAIL_SCOPE_SQL } from '../../services/session/session-access-gate';

/*
 * GET issue/getissuedetails and GET issue/getIssueDetailById read one transcript mark (RIssueDetail: note, coordinates)
 * by nIDid. Before Task 18 anyone signed in read any case's mark, and getissuedetails with no id (or the nil id) handed
 * the SP a NULL that it reads as "every mark of every case". Product rule (Task 18 fix round 1): a QFACT / Quick Mark
 * is visible to its author only (libs/permissions/src/mark-audience.ts; the other RIssueDetail reads return the
 * caller's own marks), so: a platform admin, or the mark's author. Fix round 2: the author only while they still have
 * a path to the mark's case, the paths realtime-server's session rule accepts (a TeamRelation row for (author, case),
 * or an RSessionDetail row on the mark's live session), the case resolves to something, and their access to it has
 * not ended. Other team members and session users are not readers. Run through the real HTTP stack:
 * RealtimeAuthMiddleware, realtime-server's global pipe and filter, the real DTOs, IssueController and IssueService;
 * only the DB and Redis are stand-ins (rowQuery answers by SQL identity). The look-up's answer is modelled clause by
 * clause, each clause only if the statement carries it (SQL_HAS), so a statement missing a clause fails these tests;
 * the statement itself is pinned by text below and run read-only on the acl stack's Postgres (task-18-report.md).
 */

const SECRET = 'issue-details-secret';
const AUTHOR = '11111111-1111-4111-8111-111111111111'; // team of CASE_A, author of MARK_A / MARK_A_NOCASE
const ADMIN = '22222222-2222-4222-8222-222222222222'; // platform admin, on no team
const STRANGER = '33333333-3333-4333-8333-333333333333'; // team of CASE_B only
const ENDED_AUTHOR = '44444444-4444-4444-8444-444444444444'; // team of CASE_A, access to CASE_A ended, author of MARK_E
const ASSIGNED = '55555555-5555-4555-8555-555555555555'; // on no team, assigned to SES_A (RSessionDetail), author of nothing
const TEAMMATE = '66666666-6666-4666-8666-666666666666'; // team of CASE_A, author of nothing
const LONE_AUTHOR = '77777777-7777-4777-8777-777777777777'; // on no team, assigned to nothing, author of MARK_L
const ASSIGNED_AUTHOR = '7a7a7a7a-7a7a-47a7-87a7-7a7a7a7a7a7a'; // on no team, assigned to SES_A, author of MARK_S
const DEL_ASSIGNED = '7b7b7b7b-7b7b-47b7-87b7-7b7b7b7b7b7b'; // on no team, assigned to SES_DEL (deleted) only, author of MARK_D
const XAUTH = '88888888-8888-4888-8888-888888888888'; // team of CASE_A and CASE_B, access to CASE_B ended; author of MARK_X
const YAUTH = '99999999-9999-4999-8999-999999999999'; // team of CASE_A and CASE_B, access to CASE_A ended; author of MARK_Y
const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const SES_A = 'a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5'; // a session of CASE_A
const SES_DEL = 'a6a6a6a6-a6a6-4a6a-8a6a-a6a6a6a6a6a6'; // a deleted session of CASE_A (dDelDt set)
const MARK_A = 'd1d1d1d1-0000-4000-8000-0000000000a1'; // in SES_A, nCaseid CASE_A
const MARK_A_NOCASE = 'd1d1d1d1-0000-4000-8000-0000000000a2'; // in SES_A, nCaseid NULL (legacy row): the session's case
const MARK_E = 'd1d1d1d1-0000-4000-8000-0000000000e1'; // in SES_A, nCaseid CASE_A, by ENDED_AUTHOR
const MARK_L = 'd1d1d1d1-0000-4000-8000-0000000000c1'; // in SES_A, nCaseid CASE_A, by LONE_AUTHOR
const MARK_X = 'd1d1d1d1-0000-4000-8000-0000000000b1'; // in SES_A (CASE_A) but its own nCaseid is CASE_B, by XAUTH
const MARK_Y = 'd1d1d1d1-0000-4000-8000-0000000000b2'; // in SES_A (CASE_A) but its own nCaseid is CASE_B, by YAUTH
const MARK_N = 'd1d1d1d1-0000-4000-8000-0000000000d1'; // by AUTHOR, no case of its own and no session: its case is NULL
const MARK_S = 'd1d1d1d1-0000-4000-8000-0000000000d2'; // in SES_A, nCaseid CASE_A, by ASSIGNED_AUTHOR
const MARK_D = 'd1d1d1d1-0000-4000-8000-0000000000d3'; // in SES_DEL, nCaseid CASE_A, by DEL_ASSIGNED
const MARK_NONE = 'd1d1d1d1-0000-4000-8000-0000000000d4'; // no author, no case, no session
const MARK_MISSING = 'd1d1d1d1-0000-4000-8000-0000000000ff';
const NIL = '00000000-0000-0000-0000-000000000000';

const BROWSERS: Record<string, { id: string; a: boolean }> = Object.fromEntries(
  [AUTHOR, ADMIN, STRANGER, ENDED_AUTHOR, ASSIGNED, TEAMMATE, LONE_AUTHOR, XAUTH, YAUTH, ASSIGNED_AUTHOR, DEL_ASSIGNED]
    .map((u, i) => [u, { id: `b-${i}`, a: u === ADMIN }]),
);
// TeamRelation rows (also what the separate membership reads would see: this spec shows they are not asked).
const team = [
  { u: AUTHOR, c: CASE_A }, { u: ENDED_AUTHOR, c: CASE_A }, { u: TEAMMATE, c: CASE_A }, { u: STRANGER, c: CASE_B },
  { u: XAUTH, c: CASE_A }, { u: XAUTH, c: CASE_B }, { u: YAUTH, c: CASE_A }, { u: YAUTH, c: CASE_B },
];
const ended = new Set([`${ENDED_AUTHOR}|${CASE_A}`, `${XAUTH}|${CASE_B}`, `${YAUTH}|${CASE_A}`]);
const sessions: Record<string, { c: string; assigned: string[]; deleted?: boolean }> = {
  [SES_A]: { c: CASE_A, assigned: [ASSIGNED, ASSIGNED_AUTHOR] },
  [SES_DEL]: { c: CASE_A, assigned: [DEL_ASSIGNED], deleted: true },
};
const marks: Record<string, { nSesid: string | null; nCaseid: string | null; owner: string | null }> = {
  [MARK_N]: { nSesid: null, nCaseid: null, owner: AUTHOR },
  [MARK_S]: { nSesid: SES_A, nCaseid: CASE_A, owner: ASSIGNED_AUTHOR },
  [MARK_D]: { nSesid: SES_DEL, nCaseid: CASE_A, owner: DEL_ASSIGNED },
  [MARK_NONE]: { nSesid: null, nCaseid: null, owner: null },
  [MARK_A]: { nSesid: SES_A, nCaseid: CASE_A, owner: AUTHOR },
  [MARK_A_NOCASE]: { nSesid: SES_A, nCaseid: null, owner: AUTHOR },
  [MARK_E]: { nSesid: SES_A, nCaseid: CASE_A, owner: ENDED_AUTHOR },
  [MARK_L]: { nSesid: SES_A, nCaseid: CASE_A, owner: LONE_AUTHOR },
  [MARK_X]: { nSesid: SES_A, nCaseid: CASE_B, owner: XAUTH },
  [MARK_Y]: { nSesid: SES_A, nCaseid: CASE_B, owner: YAUTH },
};
const active = (u: string | null, c: string | null) => !ended.has(`${u}|${c}`);

// The clauses of the look-up's "bOwnerOpen", as written in ISSUE_DETAIL_SCOPE_SQL (pinned by the first test below).
const CLAUSE = {
  caseNotNull: 'COALESCE(d."nCaseid", r."nCaseid") IS NOT NULL',
  // Task 30 R1: the team path needs an ACTIVE row (an inactive row is no membership). Every row in `team` above is active.
  teamPath: `EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = COALESCE(d."nCaseid", r."nCaseid") AND t."nUserid" = d."nUserid" AND t."cStatus" = 'A')`,
  sessionPath: 'EXISTS (SELECT 1 FROM "RSessionDetail" sd WHERE sd."nSesid" = r."nSesid" AND sd."nUserid" = d."nUserid" AND sd."dDelDt" IS NULL AND sd."bAssigned" IS TRUE AND r."dDelDt" IS NULL)',
  notEnded: 'NOT public.et_case_access_ended(d."nUserid", COALESCE(d."nCaseid", r."nCaseid"))',
};
const SQL_HAS = Object.fromEntries(Object.entries(CLAUSE).map(([k, v]) => [k, ISSUE_DETAIL_SCOPE_SQL.includes(v)])) as Record<keyof typeof CLAUSE, boolean>;

const rowQuery = jest.fn(async (sql: string, p: any[]): Promise<any> => {
  if (sql === ISSUE_DETAIL_SCOPE_SQL) {
    // What the look-up returns for one mark: its session, its case (the row's own, else its session's), its author, and
    // bOwnerOpen evaluated from the clauses the statement actually carries (et_case_access_ended answers false when the
    // author has no TeamRelation row or the case is NULL, so without the other clauses those marks read as open).
    const m = marks[p[0]];
    if (!m) return { success: true, data: [] };
    const ses = m.nSesid ? sessions[m.nSesid] : undefined;
    const nCaseid = m.nCaseid ?? ses?.c ?? null;
    const onTeam = team.some((t) => t.u === m.owner && t.c === nCaseid);
    const assigned = !!ses && ses.assigned.includes(m.owner as string) && !ses.deleted;
    const anyPath = SQL_HAS.teamPath || SQL_HAS.sessionPath;
    const bOwnerOpen = (!SQL_HAS.caseNotNull || nCaseid !== null)
      && (!anyPath || (SQL_HAS.teamPath && onTeam) || (SQL_HAS.sessionPath && assigned))
      && (!SQL_HAS.notEnded || active(m.owner, nCaseid));
    return { success: true, data: [{ nSesid: m.nSesid, nCaseid, nOwner: m.owner, bOwnerOpen }] };
  }
  if (sql === CASE_MEMBER_SQL) {
    const [c, u] = p;
    return { success: true, data: team.some((t) => t.u === u && t.c === c) && active(u, c) ? [{ '?column?': 1 }] : [] };
  }
  if (sql === SESSION_ACCESS_SQL) {
    const [s, u] = p;
    const ses = sessions[s];
    const ok = !!ses && active(u, ses.c) && (ses.assigned.includes(u) || team.some((t) => t.u === u && t.c === ses.c));
    return { success: true, data: ok ? [{ '?column?': 1 }] : [] };
  }
  return { success: false, error: 'unexpected SQL' };
});
const rowQueryImpl = rowQuery.getMockImplementation()!;
const ROW = { nIDid: MARK_A, cNote: 'n', cONote: 'o', jCordinates: [] };
const executeRef = jest.fn(async (_name: string, _body: any): Promise<any> => ({ success: true, data: [[ROW]] }));
const db = { executeRef, rowQuery };
const rds = { getValue: jest.fn(async (key: string) => JSON.stringify(BROWSERS[key.replace('user/', '')] ?? null)), deleteValue: jest.fn() };

@Module({
  controllers: [IssueController],
  providers: [
    IssueService,
    FactService,
    { provide: UtilityService, useValue: {} },
    { provide: DbService, useValue: db },
    { provide: ExportService, useValue: {} },
    { provide: RedisDbService, useValue: rds },
    { provide: ConfigService, useValue: { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : undefined) } },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    // RealtimeServerModule's wiring for IssueController (these two routes are in none of its exclude lists).
    consumer.apply(RealtimeAuthMiddleware).forRoutes(IssueController);
  }
}

const bearer = (u: string) => ({ Authorization: `Bearer ${jwt.sign({ userId: u, broweserId: BROWSERS[u].id }, SECRET)}` });

const ROUTES = [
  { name: 'GET issue/getissuedetails', path: '/issue/getissuedetails', sp: 'realtime_get_issue_details' },
  { name: 'GET issue/getIssueDetailById', path: '/issue/getIssueDetailById', sp: 'realtime_get_issuedetail_by_id' },
  // The legacy FE's spelling (angular-etabella-com realtime/services/issue/issue.service.ts:61); Express routes ignore case.
  { name: 'GET issue/getissuedetailbyid (legacy spelling)', path: '/issue/getissuedetailbyid', sp: 'realtime_get_issuedetail_by_id' },
];

describe('one mark by id: only its author (or a platform admin) gets it', () => {
  let app: INestApplication;
  const http = () => request(app.getHttpServer());

  beforeAll(async () => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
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
    rowQuery.mockImplementation(rowQueryImpl);
  });

  it('the look-up returns the author and the mark\'s own case first; bOwnerOpen needs a case, a path to it and no end', () => {
    expect(ISSUE_DETAIL_SCOPE_SQL).toContain('d."nUserid"::text AS "nOwner"');
    expect(ISSUE_DETAIL_SCOPE_SQL).toContain('COALESCE(d."nCaseid", r."nCaseid")::text AS "nCaseid"');
    // Every clause the model above applies is in the statement, joined by AND (path clauses by OR), into "bOwnerOpen".
    for (const clause of Object.values(CLAUSE)) expect(ISSUE_DETAIL_SCOPE_SQL).toContain(clause);
    expect(ISSUE_DETAIL_SCOPE_SQL.replace(/\s+/g, ' ')).toContain(
      `(${CLAUSE.caseNotNull} AND (${CLAUSE.teamPath} OR ${CLAUSE.sessionPath}) AND ${CLAUSE.notEnded}) AS "bOwnerOpen"`,
    );
    expect(ISSUE_DETAIL_SCOPE_SQL).toContain('WHERE d."nIDid" = $1');
    // $1 only: nothing from the request but the mark id.
    expect(ISSUE_DETAIL_SCOPE_SQL).not.toMatch(/\$[2-9]/);
  });

  describe.each(ROUTES)('$name', (route) => {
    const get = (q: string, u?: string) => (u ? http().get(`${route.path}${q}`).set(bearer(u)) : http().get(`${route.path}${q}`));
    const refusedMessage = (res: request.Response) => JSON.parse(res.body.detailedError).message;

    it('serves the mark\'s author (also a legacy row with no case of its own) with the same SP arguments as before', async () => {
      for (const id of [MARK_A, MARK_A_NOCASE]) {
        const res = await get(`?nIDid=${id}`, AUTHOR);
        expect({ id, status: res.status }).toEqual({ id, status: 200 });
        expect(res.body).toEqual([ROW]);
      }
      expect(executeRef.mock.calls).toEqual([[route.sp, { nIDid: MARK_A }], [route.sp, { nIDid: MARK_A_NOCASE }]]);
    });

    it('matches the author whatever the letter case of the id the look-up returns', async () => {
      rowQuery.mockImplementation(async (sql: string, p: any[]) => (sql === ISSUE_DETAIL_SCOPE_SQL
        ? { success: true, data: [{ nSesid: SES_A, nCaseid: CASE_A, nOwner: AUTHOR.toUpperCase(), bOwnerOpen: true }] }
        : rowQueryImpl(sql, p)));
      expect((await get(`?nIDid=${MARK_A}`, AUTHOR)).status).toBe(200);
      expect((await get(`?nIDid=${MARK_A}`, TEAMMATE)).status).toBe(403);
    });

    it('refuses a teammate on the mark\'s case who is not its author (403), and never runs the SP', async () => {
      for (const id of [MARK_A, MARK_A_NOCASE]) {
        const res = await get(`?nIDid=${id}`, TEAMMATE);
        expect({ id, status: res.status }).toEqual({ id, status: 403 });
        expect(refusedMessage(res)).toBe('You are not permitted to read this mark');
      }
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('refuses a user assigned to the mark\'s session who is not its author (403)', async () => {
      const res = await get(`?nIDid=${MARK_A}`, ASSIGNED);
      expect(res.status).toBe(403);
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('refuses a non-member (403) and an unknown mark the same way (no existence oracle)', async () => {
      for (const [id, u] of [[MARK_A, STRANGER], [MARK_MISSING, AUTHOR]]) {
        const res = await get(`?nIDid=${id}`, u);
        expect({ id, u, status: res.status }).toEqual({ id, u, status: 403 });
        expect(refusedMessage(res)).toBe('You are not permitted to read this mark');
      }
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('refuses the author once their access to the mark\'s case has ended (403)', async () => {
      const res = await get(`?nIDid=${MARK_E}`, ENDED_AUTHOR);
      expect(res.status).toBe(403);
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('judges a mark whose own case differs from its session\'s case on the mark\'s own case', async () => {
      // XAUTH: ended on CASE_B (the mark's own case), still open on CASE_A (the session's case) -> refused.
      expect((await get(`?nIDid=${MARK_X}`, XAUTH)).status).toBe(403);
      expect(executeRef).not.toHaveBeenCalled();
      // YAUTH: ended on CASE_A (the session's case) only -> served.
      expect((await get(`?nIDid=${MARK_Y}`, YAUTH)).status).toBe(200);
      expect(executeRef).toHaveBeenCalledWith(route.sp, { nIDid: MARK_Y });
    });

    it('refuses an author with no path to the mark\'s case: no TeamRelation row and no assignment to its session (403)', async () => {
      const res = await get(`?nIDid=${MARK_L}`, LONE_AUTHOR);
      expect(res.status).toBe(403);
      expect(refusedMessage(res)).toBe('You are not permitted to read this mark');
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('refuses the author of a mark whose case resolves to nothing (no case of its own, no session) (403)', async () => {
      expect((await get(`?nIDid=${MARK_N}`, AUTHOR)).status).toBe(403);
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('serves an author assigned to the mark\'s session who is on no team (the session path)', async () => {
      const res = await get(`?nIDid=${MARK_S}`, ASSIGNED_AUTHOR);
      expect(res.status).toBe(200);
      expect(executeRef.mock.calls).toEqual([[route.sp, { nIDid: MARK_S }]]);
    });

    it('refuses an author assigned only to a deleted session and on no team (the session rule reads live sessions only)', async () => {
      expect((await get(`?nIDid=${MARK_D}`, DEL_ASSIGNED)).status).toBe(403);
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('refuses a mark with no author, no case and no session to every caller but a platform admin (pinned)', async () => {
      for (const u of [AUTHOR, TEAMMATE, ASSIGNED, STRANGER, LONE_AUTHOR]) {
        const res = await get(`?nIDid=${MARK_NONE}`, u);
        expect({ u, status: res.status }).toEqual({ u, status: 403 });
      }
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('asks only the mark look-up: no team read and no session read for these routes', async () => {
      for (const u of [AUTHOR, TEAMMATE, ASSIGNED, STRANGER]) await get(`?nIDid=${MARK_A}`, u);
      expect(rowQuery).toHaveBeenCalled();
      expect(rowQuery.mock.calls.every(([sql, params]) => sql === ISSUE_DETAIL_SCOPE_SQL && (params as unknown[]).length === 1 && (params as unknown[])[0] === MARK_A)).toBe(true);
    });

    it('refuses (fails closed) when the look-up does not say the author\'s access is open', async () => {
      for (const bOwnerOpen of [null, undefined, 'true', 1]) {
        rowQuery.mockImplementation(async (sql: string, p: any[]) => (sql === ISSUE_DETAIL_SCOPE_SQL
          ? { success: true, data: [{ nSesid: SES_A, nCaseid: CASE_A, nOwner: AUTHOR, bOwnerOpen }] }
          : rowQueryImpl(sql, p)));
        const res = await get(`?nIDid=${MARK_A}`, AUTHOR);
        expect({ bOwnerOpen, status: res.status }).toEqual({ bOwnerOpen, status: 403 });
      }
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('serves a platform admin any mark without a look-up, including every mark the author rule refuses', async () => {
      const ids = [MARK_A, MARK_N, MARK_L, MARK_S, MARK_D, MARK_E, MARK_X, MARK_NONE];
      for (const id of ids) {
        const res = await get(`?nIDid=${id}`, ADMIN);
        expect({ id, status: res.status }).toEqual({ id, status: 200 });
      }
      expect(rowQuery).not.toHaveBeenCalled();
      expect(executeRef.mock.calls).toEqual(ids.map((id) => [route.sp, { nIDid: id }]));
    });

    it('answers 400 for a missing, empty, nil or malformed id, to everyone (the SP reads NULL and the nil id as "every mark")', async () => {
      for (const u of [AUTHOR, ADMIN]) {
        for (const q of ['', '?nIDid=', `?nIDid=${NIL}`, '?nIDid=0', '?nIDid=null', '?nIDid=undefined', '?nIDid=not-a-uuid', '?nIDid=1%27%20OR%201=1']) {
          const res = await get(q, u);
          expect({ u, q, status: res.status }).toEqual({ u, q, status: 400 });
        }
      }
      expect(executeRef).not.toHaveBeenCalled();
      expect(rowQuery).not.toHaveBeenCalled();
    });

    it('answers 500 without the dependency text and never runs the SP when the mark look-up fails', async () => {
      rowQuery.mockImplementation(async (sql: string, p: any[]) => (sql === ISSUE_DETAIL_SCOPE_SQL
        ? { success: false, error: 'column "nSessionid" does not exist' }
        : rowQueryImpl(sql, p)));
      const res = await get(`?nIDid=${MARK_A}`, AUTHOR);
      expect(res.status).toBe(500);
      expect(refusedMessage(res)).toBe('Could not check access to this mark');
      expect(JSON.stringify(res.body)).not.toMatch(/nSessionid|column|does not exist/);
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('answers a failed SP with msg -1 and a fixed message (HTTP 200 as before), no SQL / SP / Postgres text; the detail is logged', async () => {
      const pgError = Object.assign(new Error('column "bNote" does not exist'), {
        code: '42703', routine: 'errorMissingColumn', where: `PL/pgSQL function et_${route.sp}(json,refcursor) line 14 at OPEN`,
      });
      executeRef.mockResolvedValueOnce({ success: false, error: pgError });
      const logged = jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
      try {
        const res = await get(`?nIDid=${MARK_A}`, AUTHOR);
        expect(res.status).toBe(200);
        expect(res.body).toEqual({ msg: -1, value: 'Failed to fetch issue details' });
        expect(JSON.stringify(res.body)).not.toMatch(/bNote|column|42703|errorMissingColumn|PL\/pgSQL|realtime_get|does not exist/);
        expect(logged.mock.calls.some((args) => args.map(String).join(' ').includes('column "bNote" does not exist'))).toBe(true);
      } finally {
        logged.mockRestore();
      }
    });

    it('decides on the token user, never a user id in the query (which the DTO refuses anyway)', async () => {
      expect((await get(`?nIDid=${MARK_A}&nUserid=${AUTHOR}`, STRANGER)).status).toBe(400);
      expect((await get(`?nIDid=${MARK_A}&nMasterid=${AUTHOR}`, STRANGER)).status).toBe(400);
      expect(executeRef).not.toHaveBeenCalled();
      expect((await get(`?nIDid=${MARK_A}`, STRANGER)).status).toBe(403);
      expect((await get(`?nIDid=${MARK_A}`, AUTHOR)).status).toBe(200);
    });

    it('refuses a request with no token (401/403 from the auth middleware)', async () => {
      const res = await get(`?nIDid=${MARK_A}`);
      expect([401, 403]).toContain(res.status);
      expect(executeRef).not.toHaveBeenCalled();
    });
  });
});
