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
import { ISSUE_DETAIL_SCOPE_SQL, MARK_INSERT_TARGET_SQL } from '../../services/session/session-access-gate';
import { UtilityService } from '../../services/utility/utility.service';
import { IssueController } from './issue.controller';

/*
 * Task 19, issue updates and ordering, through the real HTTP stack (the harness of issue.delete.access.spec.ts):
 *  - PUT issue/updateClaimDetail (shared IssuesService, realtime.et_realtime_handle_update_claim): renames / recolours
 *    the claim nICid and makes the caller its nUserid, whatever case it is in;
 *  - POST issue/update/issuedetail/note (public.et_realtime_issue_detail_note): rewrites the note of the mark nIDid;
 *  - POST issue/sequence (realtime.et_realtime_handle_issue_secquence): upserts RIssueSequence for every jIssues nIid;
 *  - POST issue/claim/sequence (realtime.et_realtime_handle_claim_secquence): upserts RClaimSequence (and its nUserid)
 *    for every jClaims nICid.
 * Rules as for the deletes: issues and claims are case objects (a platform admin, or an active member of each
 * object's case whose access has not ended; every list element must pass); a mark is its author's (while they still
 * reach its case) or a platform admin's.
 */

const I_A = 'c1000000-0000-4000-8000-00000000000a';
const I_A2 = 'c1000000-0000-4000-8000-0000000000a2';
const I_B = 'c1000000-0000-4000-8000-00000000000b';
const I_UNKNOWN = 'c1000000-0000-4000-8000-00000000000f';
const C_A = 'c2000000-0000-4000-8000-00000000000a';
const C_A2 = 'c2000000-0000-4000-8000-0000000000a2';
const C_B = 'c2000000-0000-4000-8000-00000000000b';
const C_UNKNOWN = 'c2000000-0000-4000-8000-00000000000f';
const M_MINE = 'c3000000-0000-4000-8000-00000000000a';
const M_MATE = 'c3000000-0000-4000-8000-0000000000a2';
const M_B = 'c3000000-0000-4000-8000-00000000000b';
const M_ENDED = 'c3000000-0000-4000-8000-0000000000ed';
const M_UNKNOWN = 'c3000000-0000-4000-8000-00000000000f';
const TEAMMATE = '66666666-6666-4666-8666-666666666666';
const SES = 'c4000000-0000-4000-8000-00000000000a';
const SES_B = 'c4000000-0000-4000-8000-00000000000b'; // a session of CASE_B (fix round 1)
const NIL = '00000000-0000-0000-0000-000000000000';

const MARKS: Record<string, { nOwner: string; nCaseid: string; bOwnerOpen: boolean; nSesid?: string }> = {
  [M_MINE]: { nOwner: MEMBER, nCaseid: CASE_A, bOwnerOpen: true },
  [M_MATE]: { nOwner: TEAMMATE, nCaseid: CASE_A, bOwnerOpen: true },
  [M_B]: { nOwner: STRANGER, nCaseid: CASE_B, bOwnerOpen: true, nSesid: SES_B },
  [M_ENDED]: { nOwner: ENDED, nCaseid: CASE_A, bOwnerOpen: false },
};

const world = caseObjectWorld({
  issue: { [I_A]: CASE_A, [I_A2]: CASE_A, [I_B]: CASE_B },
  claim: { [C_A]: CASE_A, [C_A2]: CASE_A, [C_B]: CASE_B },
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
  // Task 20 Addendum 12 (refusals: issue.mark-write.access.spec.ts): SES is a live session of CASE_A, MEMBER on its team.
  if (sql === MARK_INSERT_TARGET_SQL) {
    return { success: true, data: params[1] === CASE_A && params[2] === SES ? [{ bAdmin: params[0] === ADMIN, bPath: params[0] === MEMBER, bEnded: false }] : [] };
  }
  return world.rowQuery(sql, params);
});
const db = { rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1, message: 'Done' }]] })) };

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

const textOf = (res: request.Response) => (typeof res.body?.detailedError === 'string' ? JSON.parse(res.body.detailedError).message : undefined);
const NO_DB_TEXT = /ECONNREFUSED|secret_table|select|et_realtime|realtime_/i;

describe('realtime issue updates and ordering: only a member of the object\'s case (a mark: its author) or a platform admin changes it', () => {
  let app: INestApplication;
  const call = (verb: 'put' | 'post' | 'delete', path: string, user: string, body: Record<string, unknown>) =>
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

  describe('PUT issue/updateClaimDetail', () => {
    const update = (user: string, body: Record<string, unknown>) => call('put', 'updateClaimDetail', user, { cCategory: 'Quantum', ...body });

    it('refuses a member of another case, an inactive team row, an ended member and an unknown claim: 403, nothing written', async () => {
      for (const [user, nICid] of [[STRANGER, C_A], [INACTIVE, C_A], [ENDED, C_A], [MEMBER, C_B], [MEMBER, C_UNKNOWN]]) {
        const res = await update(user, { nICid });
        expect({ user, nICid, status: res.status, text: textOf(res) }).toEqual({ user, nICid, status: 403, text: 'You are not permitted to change this claim' });
      }
      expect(writes()).toEqual([]);
    });

    it('updates for an active member (or a platform admin on any case) with the same SP arguments as before', async () => {
      const res = await update(MEMBER, { nICid: C_A });
      expect([res.status, res.body]).toEqual([200, { msg: 1, message: 'Done' }]);
      expect((await update(ADMIN, { nICid: C_B })).status).toBe(200);
      expect(writes()).toEqual([
        ['realtime_handle_update_claim', { nICid: C_A, cCategory: 'Quantum', nUserid: MEMBER, nMasterid: MEMBER }, 'realtime'],
        ['realtime_handle_update_claim', { nICid: C_B, cCategory: 'Quantum', nUserid: ADMIN, nMasterid: ADMIN }, 'realtime'],
      ]);
    });

    it('answers 400 for a malformed, nil or missing claim id and looks nothing up; a failed look-up is a 503 with no database text', async () => {
      for (const nICid of ['not-a-uuid', NIL, undefined]) expect([nICid, (await update(MEMBER, { nICid })).status]).toEqual([nICid, 400]);
      expect(world.lookups()).toEqual([]);
      world.failNext();
      const res = await update(MEMBER, { nICid: C_A });
      expect([res.status, textOf(res)]).toEqual([503, 'Could not check access to this case']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries', async () => {
      expect((await update(STRANGER, { nICid: C_A, nUserid: MEMBER, nMasterid: MEMBER })).status).toBe(403);
      expect((await update(MEMBER, { nICid: C_A, nUserid: STRANGER, nMasterid: STRANGER })).status).toBe(200);
      expect(world.lookups()).toEqual([['claim', STRANGER, [C_A]], ['claim', MEMBER, [C_A]]]);
      expect(writes()).toEqual([['realtime_handle_update_claim', { nICid: C_A, cCategory: 'Quantum', nUserid: MEMBER, nMasterid: MEMBER }, 'realtime']]);
    });
  });

  describe('POST issue/update/issuedetail/note (a mark: its author or a platform admin)', () => {
    const note = (user: string, body: Record<string, unknown>) => call('post', 'update/issuedetail/note', user, { cNote: 'new note', ...body });

    it('refuses a teammate\'s mark, another case\'s mark, an unknown mark and the mark of an author whose access ended: 403', async () => {
      for (const [user, nIDid] of [[MEMBER, M_MATE], [MEMBER, M_B], [MEMBER, M_UNKNOWN], [ENDED, M_ENDED], [STRANGER, M_MINE]]) {
        const res = await note(user, { nIDid });
        expect({ user, nIDid, status: res.status, text: textOf(res) }).toEqual({ user, nIDid, status: 403, text: 'You are not permitted to change this mark' });
      }
      expect(writes()).toEqual([]);
    });

    it('rewrites its author\'s note with the same SP arguments as before; a platform admin rewrites any mark\'s', async () => {
      const res = await note(MEMBER, { nIDid: M_MINE });
      expect([res.status, res.body]).toEqual([201, { msg: 1, message: 'Done' }]);
      expect((await note(ADMIN, { nIDid: M_B })).status).toBe(201);
      expect(writes()).toEqual([
        ['realtime_issue_detail_note', { nIDid: M_MINE, cNote: 'new note', nUserid: MEMBER, nMasterid: MEMBER }],
        ['realtime_issue_detail_note', { nIDid: M_B, cNote: 'new note', nUserid: ADMIN, nMasterid: ADMIN }],
      ]);
    });

    it('answers 400 for a malformed, nil or missing mark id and looks nothing up; a failed look-up is a 500 with no database text', async () => {
      for (const nIDid of ['not-a-uuid', NIL, undefined]) expect([nIDid, (await note(MEMBER, { nIDid })).status]).toEqual([nIDid, 400]);
      expect(markLookups).toEqual([]);
      failMarkLookup = true;
      const res = await note(MEMBER, { nIDid: M_MINE });
      expect([res.status, textOf(res)]).toEqual([500, 'Could not check access to this mark']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user: a body user id is refused by the DTO, the look-up reads the token user', async () => {
      expect((await note(MEMBER, { nIDid: M_MINE, nUserid: STRANGER })).status).toBe(400);
      expect((await note(STRANGER, { nIDid: M_MINE })).status).toBe(403);
      expect(writes()).toEqual([]);
    });
  });

  describe.each([
    {
      path: 'sequence', kind: 'issue', list: 'jIssues', field: 'nIid', sp: 'realtime_handle_issue_secquence',
      mine: [I_A, I_A2], foreign: I_B, unknown: I_UNKNOWN, refused: 'You are not permitted to re-order these issues',
    },
    {
      path: 'claim/sequence', kind: 'claim', list: 'jClaims', field: 'nICid', sp: 'realtime_handle_claim_secquence',
      mine: [C_A, C_A2], foreign: C_B, unknown: C_UNKNOWN, refused: 'You are not permitted to re-order these claims',
    },
  ])('POST issue/$path', ({ path, kind, list, field, sp, mine, foreign, unknown, refused }) => {
    const rows = (ids: unknown[]) => ids.map((id, i) => ({ [field]: id, nSequence: i + 1 }));
    const order = (user: string, ids: unknown[], more: Record<string, unknown> = {}) =>
      call('post', path, user, { nUserid: user, [list]: rows(ids), ...more });

    it('refuses a member of another case, an inactive team row, an ended member and an unknown id: 403, nothing written', async () => {
      for (const [user, id] of [[STRANGER, mine[0]], [INACTIVE, mine[0]], [ENDED, mine[0]], [MEMBER, foreign], [MEMBER, unknown]]) {
        const res = await order(user, [id]);
        expect({ user, id, status: res.status, text: textOf(res) }).toEqual({ user, id, status: 403, text: refused });
      }
      expect(writes()).toEqual([]);
    });

    it('re-orders for an active member (or a platform admin across cases) with the same SP arguments as before', async () => {
      const res = await order(MEMBER, mine);
      expect([res.status, res.body]).toEqual([201, [{ msg: 1, message: 'Done' }]]);
      expect((await order(ADMIN, [mine[0], foreign])).status).toBe(201);
      expect(writes()).toEqual([
        [sp, { nUserid: MEMBER, [list]: rows(mine) }, 'realtime'],
        [sp, { nUserid: ADMIN, [list]: rows([mine[0], foreign]) }, 'realtime'],
      ]);
    });

    it('one id of another case in the list refuses the whole list before any write', async () => {
      const res = await order(MEMBER, [mine[0], foreign]);
      expect([res.status, textOf(res)]).toEqual([403, refused]);
      expect(world.lookups()).toEqual([[kind, MEMBER, [mine[0], foreign]]]);
      expect(writes()).toEqual([]);
    });

    it('answers 400 for an empty list or a malformed or nil id and looks nothing up; a failed look-up is a 500 with no database text', async () => {
      for (const ids of [[], ['not-a-uuid'], [mine[0], NIL], [undefined]]) expect([ids, (await order(MEMBER, ids)).status]).toEqual([ids, 400]);
      expect(world.lookups()).toEqual([]);
      world.failNext();
      const res = await order(MEMBER, [mine[0]]);
      expect([res.status, textOf(res)]).toEqual([500, 'Could not check access to this case']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries (the SP gets the token user too)', async () => {
      expect((await order(STRANGER, [mine[0]], { nUserid: MEMBER })).status).toBe(403);
      expect((await order(MEMBER, [mine[0]], { nUserid: STRANGER })).status).toBe(201);
      expect(world.lookups().map(([, user]) => user)).toEqual([STRANGER, MEMBER]);
      expect(writes()).toEqual([[sp, { nUserid: MEMBER, [list]: rows([mine[0]]) }, 'realtime']]);
    });
  });

  /*
   * Fix round 1. The three update routes that undid the gates above:
   *  - I1a PUT issue/updateIssue (shared IssuesService, et_realtime_handle_issue_master 'U'): sets the issue's nICid
   *    and nCaseid from the body by nIid alone, so a member of case B could move an issue of case A into B and then
   *    pass the delete gate. Now the issue gate on nIid, and a sent nCaseid / nICid must be the issue's own case.
   *  - I1b PUT issue/updateIssueDetail (et_realtime_handle_issue_detail 'U'): rewrites the mark nIDid, sets its
   *    nUserid to the caller and its nCaseid / nSessionid from the body, so any caller became its "open author". Now
   *    the mark gate on nIDid, and a sent nCaseid / nSessionid must be the mark's own.
   *  - I1c PUT issue/updateCategory (et_realtime_handle_issue_category 'U'): overwrites cCategory / nUserid of the
   *    claim nICid by the id alone. Now the claim gate, as updateClaimDetail.
   */
  describe('PUT issue/updateIssue (fix round 1, I1a)', () => {
    const update = (user: string, body: Record<string, unknown>) =>
      call('put', 'updateIssue', user, { cIName: 'Delay', cColor: '2a6fdb', nICid: C_A, nCaseid: CASE_A, ...body });
    const args = (nIid: string, user: string, more: Record<string, unknown> = {}) =>
      ({ nIid, cIName: 'Delay', cColor: '2a6fdb', nICid: C_A, nCaseid: CASE_A, ...more, nUserid: user, nMasterid: user, cPermission: 'U' });

    it('refuses a member of another case, an inactive team row, an ended member and an unknown issue: 403, nothing written', async () => {
      for (const [user, nIid] of [[STRANGER, I_A], [INACTIVE, I_A], [ENDED, I_A], [MEMBER, I_B], [MEMBER, I_UNKNOWN]]) {
        const res = await update(user, { nIid });
        expect({ user, nIid, status: res.status, text: textOf(res) }).toEqual({ user, nIid, status: 403, text: 'You are not permitted to change this issue' });
      }
      expect(writes()).toEqual([]);
    });

    it('the two-step bypass: a member of case B moving an issue of case A into B is refused (an admin too); the SP is never called', async () => {
      const intoB = { nIid: I_A, nCaseid: CASE_B, nICid: C_B };
      const res = await update(STRANGER, intoB);
      expect([res.status, textOf(res)]).toEqual([403, 'You are not permitted to change this issue']);
      for (const body of [intoB, { nIid: I_A, nCaseid: CASE_B }, { nIid: I_A, nICid: C_B }, { nIid: I_A, nICid: C_UNKNOWN }]) {
        const moved = await update(ADMIN, body);
        expect([body, moved.status, textOf(moved)]).toEqual([body, 403, 'You are not permitted to move this issue to another case']);
      }
      expect((await update(MEMBER, { nIid: I_A, nICid: C_B })).status).toBe(403);
      expect(writes()).toEqual([]);
    });

    it('a same-case update (an active member, or a platform admin on any case) calls the SP with the same arguments as before', async () => {
      const res = await update(MEMBER, { nIid: I_A });
      expect([res.status, res.body]).toEqual([200, [{ msg: 1, message: 'Done' }]]);
      expect((await update(MEMBER, { nIid: I_A2, nICid: C_A2 })).status).toBe(200);
      expect((await update(ADMIN, { nIid: I_B, nCaseid: CASE_B, nICid: C_B })).status).toBe(200);
      expect(writes()).toEqual([
        ['realtime_handle_issue_master', args(I_A, MEMBER)],
        ['realtime_handle_issue_master', args(I_A2, MEMBER, { nICid: C_A2 })],
        ['realtime_handle_issue_master', args(I_B, ADMIN, { nCaseid: CASE_B, nICid: C_B })],
      ]);
    });

    it('answers 400 for a malformed, nil or missing issue id and looks nothing up; a failed look-up is a 503 with no database text', async () => {
      for (const nIid of ['not-a-uuid', NIL, undefined]) expect([nIid, (await update(MEMBER, { nIid })).status]).toEqual([nIid, 400]);
      expect(world.lookups()).toEqual([]);
      world.failNext();
      const res = await update(MEMBER, { nIid: I_A });
      expect([res.status, textOf(res)]).toEqual([503, 'Could not check access to this case']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries (the SP gets the token user too)', async () => {
      expect((await update(STRANGER, { nIid: I_A, nUserid: MEMBER, nMasterid: MEMBER })).status).toBe(403);
      expect((await update(MEMBER, { nIid: I_A, nUserid: STRANGER, nMasterid: STRANGER })).status).toBe(200);
      expect(world.lookups()).toEqual([['issue', STRANGER, [I_A]], ['issue', MEMBER, [I_A]], ['claim', MEMBER, [C_A]]]);
      expect(writes()).toEqual([['realtime_handle_issue_master', args(I_A, MEMBER)]]);
    });
  });

  describe('PUT issue/updateIssueDetail (fix round 1, I1b: a mark is its author\'s or a platform admin\'s)', () => {
    // Task 20 Addendum 14: nCaseid and nSessionid are required on a mark write (absent, the SP writes NULL), so the
    // default body carries the mark's own (M_MINE's).
    const detail = (more: Record<string, unknown> = {}) =>
      ({ cONote: 'o', cNote: 'n', cIidStr: [], nLID: I_A, cPageno: '1', jCordinates: [], cTranscript: 'Y', nCaseid: CASE_A, nSessionid: SES, ...more });
    const update = (user: string, body: Record<string, unknown>) => call('put', 'updateIssueDetail', user, detail(body));
    const args = (user: string, more: Record<string, unknown>) => ({ ...detail(more), cPermission: 'U', nUserid: user });
    const MOVE = 'You are not permitted to move this mark to another case or session';

    it('refuses a teammate\'s mark, another case\'s mark, an unknown mark and the mark of an author whose access ended: 403, nothing written', async () => {
      for (const [user, nIDid] of [[MEMBER, M_MATE], [MEMBER, M_B], [MEMBER, M_UNKNOWN], [ENDED, M_ENDED], [STRANGER, M_MINE]]) {
        const res = await update(user, { nIDid });
        expect({ user, nIDid, status: res.status, text: textOf(res) }).toEqual({ user, nIDid, status: 403, text: 'You are not permitted to change this mark' });
      }
      expect(writes()).toEqual([]);
    });

    it('the two-step bypass: a member of case B taking over a case A mark into B is refused; nobody moves a mark to another case or session', async () => {
      const res = await update(STRANGER, { nIDid: M_MINE, nCaseid: CASE_B, nSessionid: SES_B });
      expect([res.status, textOf(res)]).toEqual([403, 'You are not permitted to change this mark']);
      for (const [user, body] of [
        [MEMBER, { nIDid: M_MINE, nCaseid: CASE_B }],
        [MEMBER, { nIDid: M_MINE, nSessionid: SES_B }],
        [MEMBER, { nIDid: M_MINE, nCaseid: CASE_A, nSessionid: SES_B }],
        [ADMIN, { nIDid: M_MINE, nCaseid: CASE_B, nSessionid: SES_B }],
        [ADMIN, { nIDid: M_UNKNOWN, nCaseid: CASE_A }],
      ] as const) {
        const moved = await update(user, body);
        expect([user, body, moved.status, textOf(moved)]).toEqual([user, body, 403, MOVE]);
      }
      expect(writes()).toEqual([]);
    });

    it('its author (or a platform admin, any mark) updates it in place with the same SP arguments as before', async () => {
      const res = await update(MEMBER, { nIDid: M_MINE, nCaseid: CASE_A, nSessionid: SES });
      expect([res.status, res.body]).toEqual([200, [{ msg: 1, message: 'Done' }]]);
      expect((await update(MEMBER, { nIDid: M_MINE, nCaseid: CASE_A.toUpperCase() })).status).toBe(200);
      // Task 20 Addendum 13: the linked issues must be the mark's case's, so M_B (CASE_B) is updated with a CASE_B issue.
      expect((await update(ADMIN, { nIDid: M_B, nCaseid: CASE_B, nSessionid: SES_B, nLID: I_B })).status).toBe(200);
      expect(writes()).toEqual([
        ['realtime_handle_issue_detail', args(MEMBER, { nIDid: M_MINE, nCaseid: CASE_A, nSessionid: SES })],
        ['realtime_handle_issue_detail', args(MEMBER, { nIDid: M_MINE, nCaseid: CASE_A.toUpperCase() })],
        ['realtime_handle_issue_detail', args(ADMIN, { nIDid: M_B, nCaseid: CASE_B, nSessionid: SES_B, nLID: I_B })],
      ]);
    });

    it('answers 400 for a malformed, nil or missing mark id and looks nothing up; a failed look-up is a 500 with no database text', async () => {
      for (const nIDid of ['not-a-uuid', NIL, undefined]) expect([nIDid, (await update(MEMBER, { nIDid })).status]).toEqual([nIDid, 400]);
      expect(markLookups).toEqual([]);
      failMarkLookup = true;
      const res = await update(MEMBER, { nIDid: M_MINE });
      expect([res.status, textOf(res)]).toEqual([500, 'Could not check access to this mark']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries (the SP gets the token user too)', async () => {
      expect((await update(STRANGER, { nIDid: M_MINE, nUserid: MEMBER })).status).toBe(403);
      expect((await update(MEMBER, { nIDid: M_MINE, nUserid: STRANGER })).status).toBe(200);
      expect(markLookups).toEqual([M_MINE, M_MINE]);
      expect(writes()).toEqual([['realtime_handle_issue_detail', args(MEMBER, { nIDid: M_MINE, nUserid: MEMBER })]]);
    });

    it('the insert branch (POST issue/insertIssueDetail) has no mark id to gate (its target gate: issue.mark-write.access.spec.ts); the SP gets the token user as nUserid', async () => {
      const res = await call('post', 'insertIssueDetail', MEMBER, detail({ nCaseid: CASE_A, nSessionid: SES }));
      expect(res.status).toBe(201);
      expect(markLookups).toEqual([]);
      expect(writes()).toEqual([['realtime_handle_issue_detail', { ...detail({ nCaseid: CASE_A, nSessionid: SES }), cPermission: 'I', nUserid: MEMBER }]]);
    });
  });

  describe('PUT issue/updateCategory (fix round 1, I1c: the claim gate, as updateClaimDetail)', () => {
    const update = (user: string, body: Record<string, unknown>) => call('put', 'updateCategory', user, { nCaseid: CASE_A, cCategory: 'Quantum', ...body });
    const args = (nICid: string, user: string, more: Record<string, unknown> = {}) =>
      ({ nICid, nCaseid: CASE_A, cCategory: 'Quantum', ...more, cICtype: 'U', nUserid: user, nMasterid: user });
    const COLOUR_READ = 'SELECT "cColor" FROM public."IssueCategory" WHERE "nICid" = $1::uuid';

    it('refuses a member of another case, an inactive team row, an ended member and an unknown claim: 403, nothing written', async () => {
      for (const [user, nICid] of [[STRANGER, C_A], [INACTIVE, C_A], [ENDED, C_A], [MEMBER, C_B], [MEMBER, C_UNKNOWN]]) {
        const res = await update(user, { nICid });
        expect({ user, nICid, status: res.status, text: textOf(res) }).toEqual({ user, nICid, status: 403, text: 'You are not permitted to change this claim' });
      }
      expect(writes()).toEqual([]);
    });

    it('updates for an active member (or a platform admin on any case) with the same SP arguments as before', async () => {
      const res = await update(MEMBER, { nICid: C_A, nUserid: MEMBER });
      expect([res.status, res.body]).toEqual([200, [{ msg: 1, message: 'Done' }]]);
      expect((await update(ADMIN, { nICid: C_B, nCaseid: CASE_B, nUserid: ADMIN })).status).toBe(200);
      expect(writes()).toEqual([
        ['realtime_handle_issue_category', args(C_A, MEMBER)],
        ['realtime_handle_issue_category', args(C_B, ADMIN, { nCaseid: CASE_B })],
      ]);
    });

    it('answers 400 for a malformed, nil or missing claim id and looks nothing up; a failed look-up is a 500 with no database text', async () => {
      for (const nICid of ['not-a-uuid', NIL, undefined]) expect([nICid, (await update(MEMBER, { nICid })).status]).toEqual([nICid, 400]);
      expect(world.lookups()).toEqual([]);
      world.failNext();
      const res = await update(MEMBER, { nICid: C_A });
      expect([res.status, textOf(res)]).toEqual([500, 'Could not check access to this case']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries, before the stored colour is read', async () => {
      expect((await update(STRANGER, { nICid: C_A, nUserid: MEMBER, cColor: 'fdff6e' })).status).toBe(403);
      expect(rowQuery.mock.calls.map(([sql]) => sql)).not.toContain(COLOUR_READ);
      expect((await update(MEMBER, { nICid: C_A, nUserid: STRANGER })).status).toBe(200);
      expect(world.lookups()).toEqual([['claim', STRANGER, [C_A]], ['claim', MEMBER, [C_A]]]);
      expect(writes()).toEqual([['realtime_handle_issue_category', args(C_A, MEMBER)]]);
    });
  });

  describe('DELETE issue/deleteCategory (Task 31: the claim gate, as updateCategory; before: no check at all)', () => {
    const remove = (user: string, body: Record<string, unknown>) => call('delete', 'deleteCategory', user, body);

    it('refuses a member of another case, an inactive team row, an ended member and an unknown claim: 403, nothing written', async () => {
      for (const [user, nICid] of [[STRANGER, C_A], [INACTIVE, C_A], [ENDED, C_A], [MEMBER, C_B], [MEMBER, C_UNKNOWN]]) {
        const res = await remove(user, { nICid });
        expect({ user, nICid, status: res.status, text: textOf(res) }).toEqual({ user, nICid, status: 403, text: 'You are not permitted to change this claim' });
      }
      expect(writes()).toEqual([]);
    });

    it('deletes for an active member (or a platform admin on any case) with the same SP arguments as before', async () => {
      expect((await remove(MEMBER, { nICid: C_A })).status).toBe(200);
      expect((await remove(ADMIN, { nICid: C_B })).status).toBe(200);
      expect(writes()).toEqual([
        ['realtime_handle_issue_category', { nICid: C_A, cICtype: 'D', nUserid: MEMBER, nMasterid: MEMBER }],
        ['realtime_handle_issue_category', { nICid: C_B, cICtype: 'D', nUserid: ADMIN, nMasterid: ADMIN }],
      ]);
    });

    it('answers 400 for a malformed or missing claim id and looks nothing up', async () => {
      for (const nICid of ['not-a-uuid', undefined]) expect([nICid, (await remove(MEMBER, { nICid })).status]).toEqual([nICid, 400]);
      expect(world.lookups()).toEqual([]);
      expect(writes()).toEqual([]);
    });
  });
});
