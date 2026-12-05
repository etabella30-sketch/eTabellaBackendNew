import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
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
 * the SP a NULL that it reads as "every mark of every case". Run through the real HTTP stack: RealtimeAuthMiddleware,
 * realtime-server's global pipe and filter, the real DTOs, IssueController and IssueService; only the DB and Redis are
 * stand-ins (rowQuery answers by SQL identity, so the rule under test is the app's own SQL, not a copy).
 */

const SECRET = 'issue-details-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111'; // team of CASE_A
const ADMIN = '22222222-2222-4222-8222-222222222222'; // platform admin, on no team
const STRANGER = '33333333-3333-4333-8333-333333333333'; // team of CASE_B only
const ENDED = '44444444-4444-4444-8444-444444444444'; // team of CASE_A, access ended
const ASSIGNED = '55555555-5555-4555-8555-555555555555'; // on no team, assigned to SES_A (RSessionDetail)
const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const SES_A = 'a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5';
const MARK_A = 'd1d1d1d1-0000-4000-8000-0000000000a1'; // in SES_A, nCaseid CASE_A
const MARK_A_NOCASE = 'd1d1d1d1-0000-4000-8000-0000000000a2'; // in SES_A, nCaseid NULL (legacy row): the session's case
const MARK_MISSING = 'd1d1d1d1-0000-4000-8000-0000000000ff';
const NIL = '00000000-0000-0000-0000-000000000000';

const BROWSERS: Record<string, { id: string; a: boolean }> = {
  [MEMBER]: { id: 'b-member', a: false }, [ADMIN]: { id: 'b-admin', a: true }, [STRANGER]: { id: 'b-stranger', a: false },
  [ENDED]: { id: 'b-ended', a: false }, [ASSIGNED]: { id: 'b-assigned', a: false },
};
const team = [{ u: MEMBER, c: CASE_A }, { u: ENDED, c: CASE_A }, { u: STRANGER, c: CASE_B }];
const ended = new Set([`${ENDED}|${CASE_A}`]);
const sessions: Record<string, { c: string; assigned: string[] }> = { [SES_A]: { c: CASE_A, assigned: [ASSIGNED] } };
const marks: Record<string, { nSesid: string | null; nCaseid: string | null }> = {
  [MARK_A]: { nSesid: SES_A, nCaseid: CASE_A },
  [MARK_A_NOCASE]: { nSesid: SES_A, nCaseid: null },
};
const active = (u: string, c: string) => !ended.has(`${u}|${c}`);

const rowQuery = jest.fn(async (sql: string, p: any[]): Promise<any> => {
  if (sql === ISSUE_DETAIL_SCOPE_SQL) {
    const m = marks[p[0]];
    return { success: true, data: m ? [{ nSesid: m.nSesid, nCaseid: m.nCaseid ?? (m.nSesid ? sessions[m.nSesid]?.c : null) }] : [] };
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

describe('one mark by id: only a reader of the mark gets it', () => {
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

  describe.each(ROUTES)('$name', (route) => {
    const get = (q: string, u?: string) => (u ? http().get(`${route.path}${q}`).set(bearer(u)) : http().get(`${route.path}${q}`));

    it('refuses a non-member (403) and never runs the SP', async () => {
      for (const id of [MARK_A, MARK_A_NOCASE]) {
        const res = await get(`?nIDid=${id}`, STRANGER);
        expect({ id, status: res.status }).toEqual({ id, status: 403 });
        expect(JSON.parse(res.body.detailedError).message).toBe('You are not permitted to read this mark');
      }
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('refuses an unknown mark the same way (no existence oracle)', async () => {
      const res = await get(`?nIDid=${MARK_MISSING}`, MEMBER);
      expect(res.status).toBe(403);
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('serves a team member of the mark\'s case (also a legacy row with no case of its own) with the same SP arguments as before', async () => {
      for (const id of [MARK_A, MARK_A_NOCASE]) {
        const res = await get(`?nIDid=${id}`, MEMBER);
        expect({ id, status: res.status }).toEqual({ id, status: 200 });
        expect(res.body).toEqual([ROW]);
      }
      expect(executeRef.mock.calls).toEqual([[route.sp, { nIDid: MARK_A }], [route.sp, { nIDid: MARK_A_NOCASE }]]);
    });

    it('serves a user assigned to the mark\'s session who is on no team (the session rule this app already applies)', async () => {
      expect((await get(`?nIDid=${MARK_A}`, ASSIGNED)).status).toBe(200);
      expect(executeRef).toHaveBeenCalledWith(route.sp, { nIDid: MARK_A });
    });

    it('refuses an ended member (403) and never runs the SP', async () => {
      const res = await get(`?nIDid=${MARK_A}`, ENDED);
      expect(res.status).toBe(403);
      expect(executeRef).not.toHaveBeenCalled();
      // Both membership reads carry the access limit's ended test; neither is asked to skip it.
      expect(CASE_MEMBER_SQL).toContain('NOT public.et_case_access_ended($2, $1)');
      expect(SESSION_ACCESS_SQL).toContain('NOT public.et_case_access_ended($2, r."nCaseid")');
      expect(rowQuery).toHaveBeenCalledWith(CASE_MEMBER_SQL, [CASE_A, ENDED]);
    });

    it('refuses a session-assigned user whose access to the case has ended', async () => {
      ended.add(`${ASSIGNED}|${CASE_A}`);
      try {
        expect((await get(`?nIDid=${MARK_A}`, ASSIGNED)).status).toBe(403);
        expect(executeRef).not.toHaveBeenCalled();
      } finally {
        ended.delete(`${ASSIGNED}|${CASE_A}`);
      }
    });

    it('serves a platform admin any mark without a membership read', async () => {
      const res = await get(`?nIDid=${MARK_A}`, ADMIN);
      expect(res.status).toBe(200);
      expect(rowQuery).not.toHaveBeenCalled();
      expect(executeRef).toHaveBeenCalledWith(route.sp, { nIDid: MARK_A });
    });

    it('answers 400 for a missing, empty, nil or malformed id, to everyone (the SP reads NULL and the nil id as "every mark")', async () => {
      for (const u of [MEMBER, ADMIN]) {
        for (const q of ['', '?nIDid=', `?nIDid=${NIL}`, '?nIDid=0', '?nIDid=null', '?nIDid=undefined', '?nIDid=not-a-uuid', '?nIDid=1%27%20OR%201=1']) {
          const res = await get(q, u);
          expect({ u, q, status: res.status }).toEqual({ u, q, status: 400 });
        }
      }
      expect(executeRef).not.toHaveBeenCalled();
      expect(rowQuery).not.toHaveBeenCalled();
    });

    it('answers 500 without the dependency text and never runs the SP when the mark lookup fails', async () => {
      rowQuery.mockImplementation(async (sql: string, p: any[]) => (sql === ISSUE_DETAIL_SCOPE_SQL
        ? { success: false, error: 'column "nSessionid" does not exist' }
        : rowQueryImpl(sql, p)));
      const res = await get(`?nIDid=${MARK_A}`, MEMBER);
      expect(res.status).toBe(500);
      expect(JSON.parse(res.body.detailedError).message).toBe('Could not check access to this mark');
      expect(JSON.stringify(res.body)).not.toMatch(/nSessionid|column|does not exist/);
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('refuses (fails closed) and never runs the SP when the membership lookups fail', async () => {
      rowQuery.mockImplementation(async (sql: string, p: any[]) => (sql === ISSUE_DETAIL_SCOPE_SQL
        ? rowQueryImpl(sql, p)
        : { success: false, error: 'connection reset' }));
      const res = await get(`?nIDid=${MARK_A}`, MEMBER);
      expect(res.status).toBe(403);
      expect(JSON.stringify(res.body)).not.toContain('connection reset');
      expect(executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, never a user id in the query (which the DTO refuses anyway)', async () => {
      const spoof = await get(`?nIDid=${MARK_A}&nUserid=${MEMBER}`, STRANGER);
      expect(spoof.status).toBe(400);
      const spoofMaster = await get(`?nIDid=${MARK_A}&nMasterid=${MEMBER}`, STRANGER);
      expect(spoofMaster.status).toBe(400);
      expect(executeRef).not.toHaveBeenCalled();

      expect((await get(`?nIDid=${MARK_A}`, STRANGER)).status).toBe(403);
      expect(rowQuery).toHaveBeenCalledWith(CASE_MEMBER_SQL, [CASE_A, STRANGER]);
      expect(rowQuery).toHaveBeenCalledWith(SESSION_ACCESS_SQL, [SES_A, STRANGER]);
      expect(rowQuery.mock.calls.every(([, params]) => !(params as unknown[]).includes(MEMBER))).toBe(true);
    });

    it('refuses a request with no token (401/403 from the auth middleware)', async () => {
      const res = await get(`?nIDid=${MARK_A}`);
      expect([401, 403]).toContain(res.status);
      expect(executeRef).not.toHaveBeenCalled();
    });
  });
});
