import { INestApplication, Logger, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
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
import { UtilityService } from '../../services/utility/utility.service';
import { IssueController } from './issue.controller';

/*
 * Task 20, the issue and claim insert branches Task 19 left unchanged, and Addendum 14 for updateIssue, through the real
 * HTTP stack (the shared IssuesController over IssuesService, mounted as realtime-server mounts it; only the database is
 * mocked by the shared case-object world):
 *  - POST issue/insertIssue (public.et_realtime_handle_issue_master 'I') inserts an RIssueMaster row with the body's
 *    nCaseid and nICid; POST issue/insertCategory (public.et_realtime_handle_issue_category 'I') inserts an IssueCategory
 *    row with the body's nCaseid. Before: any token user, into any case (the case-access interceptor refuses only an
 *    ended member of the body's case). Now: both ids required; the claim (insertIssue) and the case (insertCategory)
 *    resolved on the server; a platform admin or an active member of that case whose access has not ended; the claim
 *    must be of the body's case, admins included.
 *  - PUT issue/updateIssue ('U') writes the body's nCaseid / nICid as they are, NULL when absent (the issue detached
 *    from its case or claim): both are required (400) before any look-up.
 */

const C_A = 'e2000000-0000-4000-8000-00000000000a';
const C_A2 = 'e2000000-0000-4000-8000-0000000000a2';
const C_B = 'e2000000-0000-4000-8000-00000000000b';
const C_NONE = 'e2000000-0000-4000-8000-00000000000e'; // a claim with no case
const C_UNKNOWN = 'e2000000-0000-4000-8000-00000000000f';
const I_A = 'e1000000-0000-4000-8000-00000000000a';
const CASE_UNKNOWN = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const NIL = '00000000-0000-0000-0000-000000000000';

const world = caseObjectWorld({
  claim: { [C_A]: CASE_A, [C_A2]: CASE_A, [C_B]: CASE_B, [C_NONE]: null },
  issue: { [I_A]: CASE_A },
});
const db = { rowQuery: world.rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1, message: 'Done' }]] })) };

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
const ISSUE_REFUSED = 'You are not permitted to add an issue to this case';
const CLAIM_REFUSED = 'You are not permitted to add a claim to this case';
const CASE_REQUIRED = 'A case id is required';
const CLAIM_REQUIRED = 'A claim id is required';

describe('realtime issue and claim inserts: only a member of the case (or a platform admin) adds to it', () => {
  let app: INestApplication;
  const call = (verb: 'put' | 'post', path: string, user: string, body: Record<string, unknown>) =>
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
    world.rowQuery.mockClear();
  });

  describe('POST issue/insertIssue', () => {
    const insert = (user: string, body: Record<string, unknown>) =>
      call('post', 'insertIssue', user, { nIid: 0, cIName: 'Delay', cColor: '2a6fdb', nICid: C_A, nCaseid: CASE_A, ...body });
    const args = (user: string, more: Record<string, unknown> = {}) =>
      ({ nIid: null, cIName: 'Delay', cColor: '2a6fdb', nICid: C_A, nCaseid: CASE_A, ...more, nUserid: user, nMasterid: user, cPermission: 'I' });

    it('refuses a member of another case, an inactive team row, an ended member, an unknown claim and a claim with no case: 403, nothing written', async () => {
      for (const [user, nICid] of [[STRANGER, C_A], [INACTIVE, C_A], [ENDED, C_A], [MEMBER, C_UNKNOWN], [MEMBER, C_NONE], [MEMBER, C_B]]) {
        const res = await insert(user, { nICid });
        expect({ user, nICid, status: res.status, text: textOf(res) }).toEqual({ user, nICid, status: 403, text: ISSUE_REFUSED });
      }
      expect(writes()).toEqual([]);
    });

    it('the claim must be of the body\'s case, admins included: a stranger cannot put an issue of case B into case A or the reverse', async () => {
      for (const [user, nCaseid, nICid] of [
        [STRANGER, CASE_A, C_B], [MEMBER, CASE_B, C_A], [ADMIN, CASE_A, C_B], [ADMIN, CASE_UNKNOWN, C_A], [ADMIN, CASE_A, C_NONE],
      ]) {
        const res = await insert(user, { nCaseid, nICid });
        expect({ user, nCaseid, nICid, status: res.status, text: textOf(res) }).toEqual({ user, nCaseid, nICid, status: 403, text: ISSUE_REFUSED });
      }
      expect(writes()).toEqual([]);
    });

    it('inserts for an active member (or a platform admin on any case) with the same SP arguments as before', async () => {
      const res = await insert(MEMBER, {});
      expect([res.status, res.body]).toEqual([201, [{ msg: 1, message: 'Done' }]]);
      expect((await insert(MEMBER, { nICid: C_A2.toUpperCase(), nCaseid: CASE_A.toUpperCase() })).status).toBe(201);
      expect((await insert(ADMIN, { nICid: C_B, nCaseid: CASE_B })).status).toBe(201);
      expect(writes()).toEqual([
        ['realtime_handle_issue_master', args(MEMBER)],
        ['realtime_handle_issue_master', args(MEMBER, { nICid: C_A2.toUpperCase(), nCaseid: CASE_A.toUpperCase() })],
        ['realtime_handle_issue_master', args(ADMIN, { nICid: C_B, nCaseid: CASE_B })],
      ]);
    });

    it('answers 400 for a missing, nil or malformed case or claim id and looks nothing up; a failed look-up is a 503 with no database text', async () => {
      for (const body of [{ nCaseid: undefined }, { nCaseid: 'null' }, { nCaseid: NIL }, { nICid: undefined }, { nICid: '0' }, { nICid: NIL }, { nICid: 'not-a-uuid' }]) {
        expect([body, (await insert(MEMBER, body)).status]).toEqual([body, 400]);
      }
      expect(textOf(await insert(MEMBER, { nCaseid: undefined }))).toBe(CASE_REQUIRED);
      expect(textOf(await insert(MEMBER, { nICid: NIL }))).toBe(CLAIM_REQUIRED);
      expect(world.lookups()).toEqual([]);
      world.failNext();
      const res = await insert(MEMBER, {});
      expect([res.status, textOf(res)]).toEqual([503, 'Could not check access to this case']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries (the SP gets the token user too)', async () => {
      expect((await insert(STRANGER, { nUserid: MEMBER, nMasterid: MEMBER })).status).toBe(403);
      expect((await insert(MEMBER, { nUserid: STRANGER, nMasterid: STRANGER })).status).toBe(201);
      expect(world.lookups()).toEqual([['claim', STRANGER, [C_A]], ['claim', MEMBER, [C_A]]]);
      expect(writes()).toEqual([['realtime_handle_issue_master', args(MEMBER)]]);
    });
  });

  describe('POST issue/insertCategory', () => {
    const insert = (user: string, body: Record<string, unknown>) => call('post', 'insertCategory', user, { nICid: null, nCaseid: CASE_A, cCategory: 'Quantum', ...body });
    const args = (user: string, more: Record<string, unknown> = {}) =>
      ({ nICid: null, nCaseid: CASE_A, cCategory: 'Quantum', ...more, nUserid: user, nMasterid: user, cICtype: 'I' });

    it('refuses a member of another case, an inactive team row, an ended member and an unknown case: 403, nothing written', async () => {
      for (const [user, nCaseid] of [[STRANGER, CASE_A], [INACTIVE, CASE_A], [ENDED, CASE_A], [MEMBER, CASE_B], [MEMBER, CASE_UNKNOWN], [ADMIN, CASE_UNKNOWN]]) {
        const res = await insert(user, { nCaseid });
        expect({ user, nCaseid, status: res.status, text: textOf(res) }).toEqual({ user, nCaseid, status: 403, text: CLAIM_REFUSED });
      }
      expect(writes()).toEqual([]);
    });

    it('inserts for an active member (or a platform admin on any case) with the same SP arguments as before', async () => {
      const res = await insert(MEMBER, { nUserid: MEMBER });
      expect([res.status, res.body]).toEqual([201, [{ msg: 1, message: 'Done' }]]);
      expect((await insert(ADMIN, { nCaseid: CASE_B })).status).toBe(201);
      expect(writes()).toEqual([
        ['realtime_handle_issue_category', args(MEMBER)],
        ['realtime_handle_issue_category', args(ADMIN, { nCaseid: CASE_B })],
      ]);
    });

    it('answers 400 for a missing, nil or malformed case id and looks nothing up; a failed look-up is a 503 with no database text', async () => {
      for (const nCaseid of [undefined, 'null', NIL, 'not-a-uuid']) expect([nCaseid, (await insert(MEMBER, { nCaseid })).status]).toEqual([nCaseid, 400]);
      expect(textOf(await insert(MEMBER, { nCaseid: NIL }))).toBe(CASE_REQUIRED);
      expect(world.lookups()).toEqual([]);
      world.failNext();
      const res = await insert(MEMBER, {});
      expect([res.status, textOf(res)]).toEqual([503, 'Could not check access to this case']);
      expect(JSON.stringify(res.body)).not.toMatch(NO_DB_TEXT);
      expect(writes()).toEqual([]);
    });

    it('checks the token user, whatever user id the body carries (the SP gets the token user too)', async () => {
      expect((await insert(STRANGER, { nUserid: MEMBER })).status).toBe(403);
      expect((await insert(MEMBER, { nUserid: STRANGER })).status).toBe(201);
      expect(world.lookups()).toEqual([['case', STRANGER, [CASE_A]], ['case', MEMBER, [CASE_A]]]);
      expect(writes()).toEqual([['realtime_handle_issue_category', args(MEMBER)]]);
    });
  });

  describe('PUT issue/updateIssue (Addendum 14)', () => {
    const update = (user: string, body: Record<string, unknown>) =>
      call('put', 'updateIssue', user, { nIid: I_A, cIName: 'Delay', cColor: '2a6fdb', nICid: C_A, nCaseid: CASE_A, ...body });

    it('answers 400 when nCaseid or nICid is missing (the SP would write NULL and detach the issue), before any look-up, admins included', async () => {
      for (const [user, body, text] of [
        [MEMBER, { nCaseid: undefined }, CASE_REQUIRED], [MEMBER, { nCaseid: 'null' }, CASE_REQUIRED], [MEMBER, { nICid: undefined }, CLAIM_REQUIRED],
        [MEMBER, { nICid: '0' }, CLAIM_REQUIRED], [MEMBER, { nCaseid: NIL }, CASE_REQUIRED], [ADMIN, { nCaseid: undefined, nICid: undefined }, CASE_REQUIRED],
      ] as const) {
        const res = await update(user, body);
        expect([user, body, res.status, textOf(res)]).toEqual([user, body, 400, text]);
      }
      expect(world.lookups()).toEqual([]);
      expect(writes()).toEqual([]);
    });
  });
});
