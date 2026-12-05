import { INestApplication, Logger, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { CaseAccessGateService } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { CASE_OBJECTS_ACCESS_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import {
  ADMIN, bearer, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { RealtimeAuthInjectMiddleware } from '../../middleware/realtime-auth.middleware';
import { FactService } from '../../services/fact/fact.service';
import { UtilityService } from '../../services/utility/utility.service';
import { FactController } from './fact.controller';

/*
 * Task 26 (C1 reads, audit §3.2): realtime-server GET fact/factcontact, fact/factshared and fact/facttask read one
 * FACT's contacts, share list and tasks by nFSid. Their only rule was the fact view rule (callerCanViewFact: owner or
 * FMShared recipient), so a recipient who had left the case's team, whose row was switched off or who was never on it
 * still read them. Now, after the view rule, Task 20 fix round 3 B2's rule (assertCanReadFactAsTeam: platform admin,
 * ACTIVE member of the FACT's case, or the FACT's owner assigned to a session of that case) and the access limit of
 * that case. A refusal is the route's existing empty body ([] / three empty cursors: these list reads never 403 a
 * hidden FACT) and no SP runs; a failed look-up a 500 with fixed text; the limit's 403 case_access_ended passes.
 * Harness as fact.detail.case-team.spec.ts.
 */

const F_A = 'c0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER; shared with STRANGER, INACTIVE, ADMIN, ENDED, CASE_ADMIN_B
const F_OWN = 'c0000000-0000-4000-8000-0000000000a2'; // CASE_A, owner CASE_ADMIN_B (no CASE_A row, assigned in CASE_A)
const F_B = 'c0000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER

const FACT_CASE: Record<string, string> = { [F_A]: CASE_A, [F_OWN]: CASE_A, [F_B]: CASE_B };
const FACT_OWNER: Record<string, string> = { [F_A]: MEMBER, [F_OWN]: CASE_ADMIN_B, [F_B]: STRANGER };
const VIEWERS: Record<string, string[]> = {
  [F_A]: [MEMBER, STRANGER, INACTIVE, ADMIN, ENDED, CASE_ADMIN_B],
  [F_OWN]: [CASE_ADMIN_B, MEMBER],
  [F_B]: [STRANGER],
};
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };
const ROWS = [{ nFSid: F_A, cText: 'secret' }];
const CURSORS3 = [ROWS, [{ nUserid: STRANGER }], [{ nTaskid: 't' }]];
const SP: Record<string, any> = { fact_get_contact: [ROWS], fact_get_shared: [ROWS], fact_get_task: CURSORS3 };
/** Route, SP, the rows an allowed caller gets, the body a refused caller gets. */
const ROUTES = [
  ['factcontact', 'fact_get_contact', ROWS, []],
  ['factshared', 'fact_get_shared', ROWS, []],
  ['facttask', 'fact_get_task', CURSORS3, [[], [], []]],
] as const;

const world = caseObjectWorld({ fact: FACT_CASE });
let failOwner = false;
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
  if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
    if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
    const [user, nFSid] = params;
    const nCaseid = FACT_CASE[nFSid];
    return { success: true, data: nCaseid ? [{ nCaseid, bOwnerAssigned: FACT_OWNER[nFSid] === user && (ASSIGNED[user] ?? []).includes(nCaseid) }] : [] };
  }
  return world.rowQuery(sql, params);
});
const executeRef = jest.fn(async (name: string, params: any): Promise<any> => {
  if (name === 'fact_permissions') {
    const viewers = VIEWERS[params.nFSid];
    return { success: true, data: [viewers ? [{ nFSid: params.nFSid, nUserid: FACT_OWNER[params.nFSid], bCanView: viewers.includes(params.nUserid), bCanEdit: false }] : []] };
  }
  if (name in SP) return { success: true, data: SP[name] };
  throw new Error(`unexpected SP ${name}`);
});
const db = { rowQuery, executeRef };
const spCalls = (sp: string) => executeRef.mock.calls.filter(([name]) => name === sp);

@Module({
  controllers: [FactController],
  providers: [
    FactService,
    { provide: DbService, useValue: db },
    { provide: UtilityService, useValue: { sendNotification: jest.fn() } },
    { provide: CaseAccessGateService, useValue: world.gate },
    { provide: RedisDbService, useValue: world.rds },
    { provide: ConfigService, useValue: jwtConfig },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(RealtimeAuthInjectMiddleware).forRoutes(FactController);
  }
}

describe('realtime-server fact/factcontact, factshared, facttask: the fact view rule, then the case team (Task 26, C1)', () => {
  let app: INestApplication;
  const saved = process.env.CASE_ACCESS_ENFORCE;
  const get = (route: string, user: string, query: Record<string, string>) =>
    request(app.getHttpServer()).get(`/fact/${route}`).query(query).set(bearer(user));

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.useGlobalFilters(new HttpErrorFilter());
    await app.init();
  });
  afterAll(async () => { await app?.close(); });
  beforeEach(() => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    rowQuery.mockClear();
    executeRef.mockClear();
    world.gate.check.mockClear();
    failOwner = false;
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  describe.each(ROUTES)('GET fact/%s', (route, sp, served, hidden) => {
    it('serves an active member the same rows, after the access limit of the FACT\'s case', async () => {
      const res = await get(route, MEMBER, { nFSid: F_A });
      expect(res.status).toBe(200);
      expect(res.body).toEqual(served);
      expect(spCalls(sp)).toHaveLength(1);
      expect(rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [MEMBER, [F_A]]);
      expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it.each([
      ['removed from (or never on) the case team', STRANGER],
      ['whose team row is inactive', INACTIVE],
    ])('a recipient %s gets the empty body; no SP', async (_why, user) => {
      const res = await get(route, user, { nFSid: F_A });
      expect(res.status).toBe(200);
      expect(res.body).toEqual(hidden);
      expect(spCalls(sp)).toEqual([]);
    });

    it('the FACT\'s owner assigned to a session of its case (no team row) is served, after the access limit', async () => {
      const res = await get(route, CASE_ADMIN_B, { nFSid: F_OWN });
      expect(res.body).toEqual(served);
      expect(rowQuery).toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, F_OWN]);
      expect(world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('an assignment-only recipient who is NOT the owner gets the empty body; no SP', async () => {
      const res = await get(route, CASE_ADMIN_B, { nFSid: F_A });
      expect(res.body).toEqual(hidden);
      expect(spCalls(sp)).toEqual([]);
    });

    it('serves a platform admin the view rule allows, on no team; the access limit not asked', async () => {
      const res = await get(route, ADMIN, { nFSid: F_A });
      expect(res.body).toEqual(served);
      expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('an ended member gets the access-limit 403 case_access_ended with the switch on (no SP), and is served with it off', async () => {
      const res = await get(route, ENDED, { nFSid: F_A });
      expect(res.status).toBe(403);
      expect(JSON.stringify(res.body)).toContain('case_access_ended');
      expect(spCalls(sp)).toEqual([]);
      process.env.CASE_ACCESS_ENFORCE = 'false';
      const res2 = await get(route, ENDED, { nFSid: F_A });
      expect(res2.body).toEqual(served);
    });

    it('uses the token user, never the nMasterid the query carries', async () => {
      const res = await get(route, STRANGER, { nFSid: F_A, nMasterid: MEMBER });
      expect(res.body).toEqual(hidden);
      expect(rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [STRANGER, [F_A]]);
      expect(rowQuery).not.toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [MEMBER, expect.anything()]);
      expect(spCalls(sp)).toEqual([]);
    });

    it('a failed case or owner look-up serves nothing: 500 with fixed text, no SP', async () => {
      world.failNext();
      const res = await get(route, MEMBER, { nFSid: F_A });
      expect(res.status).toBe(500);
      expect(JSON.stringify(res.body)).not.toContain('secret_table');
      failOwner = true;
      const res2 = await get(route, CASE_ADMIN_B, { nFSid: F_OWN });
      expect(res2.status).toBe(500);
      expect(spCalls(sp)).toEqual([]);
    });
  });
});
