import { INestApplication, Logger, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { CASE_ACCESS_ADMIN_SQL } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import {
  ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { CloudPlatformModule, LegacyEnvelope } from '@app/platform-cloud';
import { IssuesController, IssuesHttpModule, IssuesService } from '@app/rt-features/issues';
import { RealtimeAuthMiddleware } from '../../middleware/realtime-auth.middleware';
import { ExportService } from '../../services/export/export.service';
import { FactService } from '../../services/fact/fact.service';
import { IssueService } from '../../services/issue/issue.service';
import { ISSUE_DETAIL_SCOPE_SQL } from '../../services/session/session-access-gate';
import { UtilityService } from '../../services/utility/utility.service';
import { IssueController } from './issue.controller';

/*
 * Task 19, issue deletes: the realtime-server routes that delete issues, claims, marks and a case's demo marks by id,
 * run through the real HTTP stack: RealtimeAuthMiddleware on IssueController and the shared IssuesController (as
 * realtime-server.module.ts wires them), CloudPlatformModule's kernel ports and LegacyEnvelope over the mocked
 * DbService, main.ts' ValidationPipe and HttpErrorFilter; the real controllers, IssueService and IssuesService. Only
 * the database and Redis are stand-ins.
 *  - DELETE issue/deleteIssue, issue/delete/multi/issue (realtime.et_realtime_handle_issue_delete SD / MD): delete an
 *    issue and its marks' links, and the facts left with no issue, by nIid / jIids whatever case they are in;
 *  - DELETE issue/deleteClaim (realtime.et_realtime_handle_claim_delete): deletes a claim and its issues by nICid;
 *  - DELETE issue/deleteIssueDetail (public.et_realtime_handle_issue_detail 'D'): deletes a mark by nIDid;
 *  - POST issue/deletedemoissuedetail (public.et_realtime_demo_issues_delete): deletes the caller's marks on the demo
 *    session of nCaseid, or creates that session, and seeds the case's Unassigned claim and issue.
 * Rules: issues, claims and a case are case objects, so a platform admin or an active member (TeamRelation cStatus 'A')
 * of the object's case whose access has not ended (the plan's minimum: no guarded write route for them exists); a mark
 * is private to its author (libs/permissions/src/mark-audience.ts), so its author while ISSUE_DETAIL_SCOPE_SQL says
 * they still reach its case, or a platform admin.
 */

const I_A = 'c1000000-0000-4000-8000-00000000000a'; // issues of CASE_A
const I_A2 = 'c1000000-0000-4000-8000-0000000000a2';
const I_B = 'c1000000-0000-4000-8000-00000000000b'; // an issue of CASE_B
const I_NONE = 'c1000000-0000-4000-8000-00000000000e'; // an issue whose case resolves to nothing
const I_UNKNOWN = 'c1000000-0000-4000-8000-00000000000f';
const C_A = 'c2000000-0000-4000-8000-00000000000a'; // a claim of CASE_A
const C_B = 'c2000000-0000-4000-8000-00000000000b';
const C_UNKNOWN = 'c2000000-0000-4000-8000-00000000000f';
const M_MINE = 'c3000000-0000-4000-8000-00000000000a'; // MEMBER's mark on CASE_A
const M_MATE = 'c3000000-0000-4000-8000-0000000000a2'; // a teammate's mark on CASE_A
const M_B = 'c3000000-0000-4000-8000-00000000000b'; // STRANGER's mark on CASE_B
const M_ENDED = 'c3000000-0000-4000-8000-0000000000ed'; // ENDED's mark on CASE_A (their access has ended)
const M_UNKNOWN = 'c3000000-0000-4000-8000-00000000000f';
const TEAMMATE = '66666666-6666-4666-8666-666666666666';
const SES = 'c4000000-0000-4000-8000-00000000000a';
const NIL = '00000000-0000-0000-0000-000000000000';

const MARKS: Record<string, { nOwner: string; nCaseid: string; bOwnerOpen: boolean }> = {
  [M_MINE]: { nOwner: MEMBER, nCaseid: CASE_A, bOwnerOpen: true },
  [M_MATE]: { nOwner: TEAMMATE, nCaseid: CASE_A, bOwnerOpen: true },
  [M_B]: { nOwner: STRANGER, nCaseid: CASE_B, bOwnerOpen: true },
  [M_ENDED]: { nOwner: ENDED, nCaseid: CASE_A, bOwnerOpen: false },
};

const world = caseObjectWorld({
  issue: { [I_A]: CASE_A, [I_A2]: CASE_A, [I_B]: CASE_B, [I_NONE]: null },
  claim: { [C_A]: CASE_A, [C_B]: CASE_B },
});
let failMarkLookup = false;
const markLookups: unknown[] = [];
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
  if (sql === ISSUE_DETAIL_SCOPE_SQL) {
    markLookups.push(params[0]);
    if (failMarkLookup) { failMarkLookup = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
    const mark = MARKS[params[0]];
    return { success: true, data: mark ? [{ nSesid: SES, ...mark }] : [] };
  }
  if (sql === CASE_ACCESS_ADMIN_SQL) return { success: true, data: [{ bAdmin: params[0] === ADMIN }] };
  return world.rowQuery(sql, params);
});
const db = { rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1, message: 'Deleted' }]] })) };

@Module({
  imports: [
    CloudPlatformModule.forRoot({ envelope: new LegacyEnvelope({}) }),
    IssuesHttpModule.register({ operations: IssuesService }),
  ],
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
    consumer.apply(RealtimeAuthMiddleware).forRoutes(IssueController, IssuesController);
  }
}

/** The refusal text inside HttpErrorFilter's body. */
const textOf = (res: request.Response) => (typeof res.body?.detailedError === 'string' ? JSON.parse(res.body.detailedError).message : undefined);
const NO_DB_TEXT = /ECONNREFUSED|secret_table|select|et_realtime|realtime_/i;

describe('realtime issue deletes: only a member of the object\'s case (a mark: its author) or a platform admin deletes', () => {
  let app: INestApplication;
  const call = (verb: 'delete' | 'post', path: string, user: string, body: Record<string, unknown>) =>
    request(app.getHttpServer())[verb](`/issue/${path}`).set(bearer(user)).send(body);
  const writes = () => db.executeRef.mock.calls;

  beforeAll(async () => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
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
    markLookups.length = 0;
  });

  describe('DELETE issue/deleteIssue and issue/delete/multi/issue', () => {
    const one = (user: string, body: Record<string, unknown>) => call('delete', 'deleteIssue', user, body);
    const many = (user: string, body: Record<string, unknown>) => call('delete', 'delete/multi/issue', user, body);

    it('refuses a member of another case, an inactive team row, an unknown issue and an issue with no case: 403, nothing deleted', async () => {
      for (const [user, nIid] of [[STRANGER, I_A], [INACTIVE, I_A], [MEMBER, I_B], [MEMBER, I_UNKNOWN], [MEMBER, I_NONE]]) {
        const res = await one(user, { nIid });
        expect({ user, nIid, status: res.status, text: textOf(res) }).toEqual({ user, nIid, status: 403, text: 'You are not permitted to delete this issue' });
      }
      const res = await many(STRANGER, { jIids: [I_A] });
      expect([res.status, textOf(res)]).toEqual([403, 'You are not permitted to delete these issues']);
      expect(writes()).toEqual([]);
    });

    it('deletes for an active member of the issue\'s case, with the same SP arguments as before', async () => {
      expect((await one(MEMBER, { nIid: I_A })).status).toBe(200);
      const res = await many(MEMBER, { jIids: [I_A, I_A2] });
      expect(res.status).toBe(200);
      expect(res.body).toEqual([{ msg: 1, message: 'Deleted' }]);
      expect(writes()).toEqual([
        ['realtime_handle_issue_delete', { nIid: I_A, nUserid: MEMBER, nMasterid: MEMBER, cPermission: 'SD' }, 'realtime'],
        ['realtime_handle_issue_delete', { jIids: [I_A, I_A2], nUserid: MEMBER, nMasterid: MEMBER, cPermission: 'MD' }, 'realtime'],
      ]);
    });

    it('refuses an ended member and deletes nothing', async () => {
      expect((await one(ENDED, { nIid: I_A })).status).toBe(403);
      expect((await many(ENDED, { jIids: [I_A] })).status).toBe(403);
      expect(writes()).toEqual([]);
    });

    it('deletes any case\'s issue for a platform admin', async () => {
      expect((await one(ADMIN, { nIid: I_B })).status).toBe(200);
      expect((await many(ADMIN, { jIids: [I_A, I_B] })).status).toBe(200);
      expect(writes().map(([, p]) => [p.cPermission, p.nMasterid])).toEqual([['SD', ADMIN], ['MD', ADMIN]]);
    });

    it('answers 400 for a malformed, nil or missing id and for an empty or malformed list, and looks nothing up', async () => {
      for (const nIid of ['not-a-uuid', NIL, undefined]) expect([nIid, (await one(MEMBER, { nIid })).status]).toEqual([nIid, 400]);
      for (const jIids of [[], undefined, [I_A, 'nope'], [I_A, NIL]]) expect([jIids, (await many(MEMBER, { jIids })).status]).toEqual([jIids, 400]);
      expect(world.lookups()).toEqual([]);
      expect(writes()).toEqual([]);
    });

    it('a failed look-up is a 503 with no database text, and deletes nothing', async () => {
      for (const send of [() => one(MEMBER, { nIid: I_A }), () => many(MEMBER, { jIids: [I_A] })]) {
        world.failNext();
        const res = await send();
        expect([res.status, textOf(res)]).toEqual([503, 'Could not check access to this case']);
        expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      }
      expect(writes()).toEqual([]);
    });

    it('one issue of another case in jIids refuses the whole list before any write', async () => {
      const res = await many(MEMBER, { jIids: [I_A, I_B] });
      expect(res.status).toBe(403);
      expect(world.lookups()).toEqual([['issue', MEMBER, [I_A, I_B]]]);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries', async () => {
      expect((await one(STRANGER, { nIid: I_A, nUserid: MEMBER, nMasterid: MEMBER })).status).toBe(403);
      expect((await one(MEMBER, { nIid: I_A, nUserid: STRANGER, nMasterid: STRANGER })).status).toBe(200);
      expect(world.lookups().map(([, user]) => user)).toEqual([STRANGER, MEMBER]);
      expect(writes()).toEqual([['realtime_handle_issue_delete', { nIid: I_A, nUserid: MEMBER, nMasterid: MEMBER, cPermission: 'SD' }, 'realtime']]);
    });
  });

  describe('DELETE issue/deleteClaim', () => {
    const del = (user: string, body: Record<string, unknown>) => call('delete', 'deleteClaim', user, body);

    it('refuses a member of another case, an inactive team row and an unknown claim: 403, nothing deleted', async () => {
      for (const [user, nICid] of [[STRANGER, C_A], [INACTIVE, C_A], [MEMBER, C_B], [MEMBER, C_UNKNOWN]]) {
        const res = await del(user, { nICid });
        expect({ user, nICid, status: res.status, text: textOf(res) }).toEqual({ user, nICid, status: 403, text: 'You are not permitted to delete this claim' });
      }
      expect(writes()).toEqual([]);
    });

    it('deletes for an active member of the claim\'s case, with the same SP arguments as before', async () => {
      const res = await del(MEMBER, { nICid: C_A });
      expect(res.status).toBe(200);
      expect(res.body).toEqual([{ msg: 1, message: 'Deleted' }]);
      expect(writes()).toEqual([['realtime_handle_claim_delete', { nICid: C_A, cPermission: 'SD', nMasterid: MEMBER }, 'realtime']]);
    });

    it('refuses an ended member; a platform admin deletes any case\'s claim', async () => {
      expect((await del(ENDED, { nICid: C_A })).status).toBe(403);
      expect(writes()).toEqual([]);
      expect((await del(ADMIN, { nICid: C_B })).status).toBe(200);
      expect(writes()).toEqual([['realtime_handle_claim_delete', { nICid: C_B, cPermission: 'SD', nMasterid: ADMIN }, 'realtime']]);
    });

    it('answers 400 for a malformed, nil or missing claim id and looks nothing up; a failed look-up is a 500 with no database text', async () => {
      for (const nICid of ['not-a-uuid', NIL, undefined]) expect([nICid, (await del(MEMBER, { nICid })).status]).toEqual([nICid, 400]);
      expect(world.lookups()).toEqual([]);
      world.failNext();
      const res = await del(MEMBER, { nICid: C_A });
      expect([res.status, textOf(res)]).toEqual([500, 'Could not check access to this case']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user: the body carries no user id (the DTO refuses one), the look-up and the SP get the token user', async () => {
      expect((await del(STRANGER, { nICid: C_A })).status).toBe(403);
      expect((await del(MEMBER, { nICid: C_A, nMasterid: STRANGER })).status).toBe(400);
      expect(world.lookups()).toEqual([['claim', STRANGER, [C_A]]]);
      expect(writes()).toEqual([]);
    });
  });

  describe('DELETE issue/deleteIssueDetail (a mark: its author or a platform admin)', () => {
    const del = (user: string, body: Record<string, unknown>) => call('delete', 'deleteIssueDetail', user, body);

    it('refuses a teammate\'s mark, another case\'s mark, an unknown mark and the mark of an author whose access ended: 403', async () => {
      for (const [user, nIDid] of [[MEMBER, M_MATE], [MEMBER, M_B], [MEMBER, M_UNKNOWN], [ENDED, M_ENDED], [STRANGER, M_MINE]]) {
        const res = await del(user, { nIDid });
        expect({ user, nIDid, status: res.status, text: textOf(res) }).toEqual({ user, nIDid, status: 403, text: 'You are not permitted to change this mark' });
      }
      expect(writes()).toEqual([]);
    });

    it('deletes its author\'s mark with the same SP arguments as before; a platform admin deletes any mark', async () => {
      expect((await del(MEMBER, { nIDid: M_MINE })).status).toBe(200);
      expect((await del(ADMIN, { nIDid: M_B })).status).toBe(200);
      expect(writes()).toEqual([
        ['realtime_handle_issue_detail', { nIDid: M_MINE, nUserid: MEMBER, cPermission: 'D' }],
        ['realtime_handle_issue_detail', { nIDid: M_B, nUserid: ADMIN, cPermission: 'D' }],
      ]);
    });

    it('answers 400 for a malformed, nil or missing mark id and looks nothing up; a failed look-up is a 500 with no database text', async () => {
      for (const nIDid of ['not-a-uuid', NIL, undefined]) expect([nIDid, (await del(MEMBER, { nIDid })).status]).toEqual([nIDid, 400]);
      expect(markLookups).toEqual([]);
      failMarkLookup = true;
      const res = await del(MEMBER, { nIDid: M_MINE });
      expect([res.status, textOf(res)]).toEqual([500, 'Could not check access to this mark']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user: a body user id is refused by the DTO, the SP reads the token user', async () => {
      expect((await del(MEMBER, { nIDid: M_MINE, nUserid: STRANGER })).status).toBe(400);
      expect((await del(STRANGER, { nIDid: M_MINE })).status).toBe(403);
      expect(writes()).toEqual([]);
    });
  });

  describe('POST issue/deletedemoissuedetail (the case named by nCaseid)', () => {
    const demo = (user: string, body: Record<string, unknown>) => call('post', 'deletedemoissuedetail', user, body);
    const UNKNOWN_CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

    it('refuses a member of another case, an inactive team row and an unknown case: 403, nothing deleted or created', async () => {
      for (const [user, nCaseid] of [[STRANGER, CASE_A], [INACTIVE, CASE_A], [MEMBER, CASE_B], [MEMBER, UNKNOWN_CASE]]) {
        const res = await demo(user, { nCaseid });
        expect({ user, nCaseid, status: res.status, text: textOf(res) }).toEqual({ user, nCaseid, status: 403, text: 'You are not permitted to change this case' });
      }
      expect(writes()).toEqual([]);
    });

    it('runs for an active member of the case with the same SP arguments as before; an ended member is refused; an admin runs on any case', async () => {
      const res = await demo(MEMBER, { nCaseid: CASE_A, nUserid: MEMBER });
      expect(res.status).toBe(201);
      expect((await demo(ENDED, { nCaseid: CASE_A, nUserid: ENDED })).status).toBe(403);
      expect((await demo(ADMIN, { nCaseid: CASE_B, nUserid: ADMIN })).status).toBe(201);
      expect(writes()).toEqual([
        ['realtime_demo_issues_delete', { nCaseid: CASE_A, nUserid: MEMBER }],
        ['realtime_demo_issues_delete', { nCaseid: CASE_B, nUserid: ADMIN }],
      ]);
    });

    it('answers 400 for a malformed, nil or missing case id and looks nothing up; a failed look-up is a 500 with no database text', async () => {
      for (const nCaseid of ['not-a-uuid', NIL, undefined, 42]) expect([nCaseid, (await demo(MEMBER, { nCaseid })).status]).toEqual([nCaseid, 400]);
      expect(world.lookups()).toEqual([]);
      world.failNext();
      const res = await demo(MEMBER, { nCaseid: CASE_A });
      expect([res.status, textOf(res)]).toEqual([500, 'Could not check access to this case']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries (the SP gets the token user too)', async () => {
      expect((await demo(STRANGER, { nCaseid: CASE_A, nUserid: MEMBER })).status).toBe(403);
      expect((await demo(MEMBER, { nCaseid: CASE_A, nUserid: STRANGER })).status).toBe(201);
      expect(world.lookups()).toEqual([['case', STRANGER, [CASE_A]], ['case', MEMBER, [CASE_A]]]);
      expect(writes()).toEqual([['realtime_demo_issues_delete', { nCaseid: CASE_A, nUserid: MEMBER }]]);
    });

    it('fix round 1 (M5): the SP always gets the token user as nUserid, never the body\'s, even when the body sends none', async () => {
      expect((await demo(MEMBER, { nCaseid: CASE_A })).status).toBe(201);
      // The service itself, past the middleware (which only overwrites a body nUserid that was sent).
      await app.get(IssueService).deleteDemoIssueDetails({ nCaseid: CASE_A, nUserid: STRANGER }, MEMBER);
      expect(writes()).toEqual([
        ['realtime_demo_issues_delete', { nCaseid: CASE_A, nUserid: MEMBER }],
        ['realtime_demo_issues_delete', { nCaseid: CASE_A, nUserid: MEMBER }],
      ]);
    });
  });

  describe('DELETE issue/deleteCategory is not open (evidence, unchanged by Task 19)', () => {
    it('the SP\'s delete needs "nCaseid" = the parameter\'s nCaseid, which this route never sends: the DTO refuses one (400)', async () => {
      const res = await call('delete', 'deleteCategory', STRANGER, { nICid: C_A });
      expect(res.status).toBe(200);
      expect(writes()).toEqual([['realtime_handle_issue_category', { nICid: C_A, cICtype: 'D', nUserid: STRANGER, nMasterid: STRANGER }]]);
      expect(writes()[0][1]).not.toHaveProperty('nCaseid');
      expect((await call('delete', 'deleteCategory', STRANGER, { nICid: C_A, nCaseid: CASE_A })).status).toBe(400);
      expect(writes()).toHaveLength(1);
    });
  });
});
