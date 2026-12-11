import { INestApplication, Module, ValidationPipe } from '@nestjs/common';
import { ConfigModule, ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import { getRedisConnectionToken } from '@nestjs-modules/ioredis';
import * as cookieParser from 'cookie-parser';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { TeamSetupModule } from './team-setup.module';
import { CHANGE_USER_ROLE, PEOPLE } from './people-card.middleware';

/**
 * People and teams card plan S4 (2026-12-11): every route behind the card, through the production module and its
 * middleware, against every kind of caller. A route a caller may not use is refused with 403 before any procedure runs
 * (the only database calls are the access checks themselves). Dropping a check, or wiring a route to a looser one,
 * fails here.
 */
const SECRET = 'people-card-matrix-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const CASE = '33333333-3333-4333-8333-333333333333';
const TEAM_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const TEAM_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const P1 = 'c1c1c1c1-c1c1-4c1c-8c1c-c1c1c1c1c1c1';
const P3 = 'c3c3c3c3-c3c3-4c3c-8c3c-c3c3c3c3c3c3';
const REQ = 'abababab-abab-4bab-8bab-abababababab';
const VIEW = 'case.view_case';
const ALL_KEYS = [VIEW, ...Object.values(PEOPLE), CHANGE_USER_ROLE];

type Caller = 'super admin' | 'case admin with every key' | 'case admin with View case only' | 'case admin without keys' | 'member, not case admin';
const CALLERS: Record<Caller, { admin: boolean; caseAdmin: boolean; keys: string[] }> = {
  'super admin': { admin: true, caseAdmin: false, keys: [] },
  'case admin with every key': { admin: false, caseAdmin: true, keys: ALL_KEYS },
  'case admin with View case only': { admin: false, caseAdmin: true, keys: [VIEW] },
  'case admin without keys': { admin: false, caseAdmin: true, keys: [] },
  'member, not case admin': { admin: false, caseAdmin: false, keys: ALL_KEYS },
};

interface Route { name: string; method: 'get' | 'post'; path: string; send?: object; allowed: Caller[] }
const WRITERS: Caller[] = ['super admin', 'case admin with every key'];
const READERS: Caller[] = [...WRITERS, 'case admin with View case only'];
const team = (more: object) => ({ nCaseid: CASE, cTeamname: 'Claimant', cClr: '#336699', ...more });
const row = (more: object = {}) => ({ n: 2, e: 'p2@example.test', t: 'Claimant', r: '', d: '', ...more });
const ROUTES: Route[] = [
  { name: 'Create team', method: 'post', path: '/team-setup/teambuilder', send: team({ permission: 'N' }), allowed: WRITERS },
  { name: 'Edit team', method: 'post', path: '/team-setup/teambuilder', send: team({ nTeamid: TEAM_A, permission: 'E' }), allowed: WRITERS },
  { name: 'Delete team', method: 'post', path: '/team-setup/teamdelete', send: { nCaseid: CASE, nTeamid: TEAM_A }, allowed: WRITERS },
  { name: 'Add existing user (assignteam)', method: 'post', path: '/team-setup/assignteam',
    send: { nCaseid: CASE, jUsers: [{ u: P1, t: TEAM_A }, { u: P3, t: TEAM_B }] }, allowed: WRITERS },
  { name: 'Remove user (assignteam)', method: 'post', path: '/team-setup/assignteam', send: { nCaseid: CASE, jUsers: [] }, allowed: WRITERS },
  { name: 'Move user (assignteam)', method: 'post', path: '/team-setup/assignteam', send: { nCaseid: CASE, jUsers: [{ u: P1, t: TEAM_B }] }, allowed: WRITERS },
  { name: 'Unchanged list (assignteam)', method: 'post', path: '/team-setup/assignteam', send: { nCaseid: CASE, jUsers: [{ u: P1, t: TEAM_A }] }, allowed: READERS },
  { name: 'Set access end date', method: 'post', path: '/team-setup/accesslimit', send: { nCaseid: CASE, nUserid: P1, dAccessEnd: null }, allowed: WRITERS },
  { name: 'Import (dry run)', method: 'post', path: '/team-setup/members/bulk-add',
    send: { nCaseid: CASE, bDryRun: true, cRequestId: REQ, jRows: [row()] }, allowed: WRITERS },
  { name: 'Import with access ends', method: 'post', path: '/team-setup/members/bulk-add',
    send: { nCaseid: CASE, bDryRun: true, cRequestId: REQ, jRows: [row({ d: '2027-01-14' })] }, allowed: WRITERS },
  { name: 'Access ends (list)', method: 'get', path: `/team-setup/accesslimits?nCaseid=${CASE}`, allowed: READERS },
  { name: 'Export', method: 'get', path: `/team-setup/members/export?nCaseid=${CASE}`, allowed: READERS },
  { name: 'Teams (list)', method: 'get', path: `/team-data/teamlist?nCaseid=${CASE}`, allowed: READERS },
  { name: 'People list', method: 'get', path: `/team-setup/members/people?nCaseid=${CASE}`, allowed: READERS },
  { name: 'Find by email (Add existing user)', method: 'get', path: `/team-setup/members/find?nCaseid=${CASE}&cEmail=p2%40example.test`, allowed: WRITERS },
];

/** The access checks' own SQL. Nothing else may run for a refused caller. */
const ACCESS_CHECK = /et_my_case_allows|"TeamRelation"|FROM "TeamMaster" WHERE "nTeamid"/;

@Module({ imports: [ConfigModule.forRoot({ isGlobal: true, ignoreEnvFile: true }), TeamSetupModule] })
class Harness {}

describe('People and teams route matrix (People card plan S4)', () => {
  let app: INestApplication;
  let who = CALLERS['super admin'];
  const db = {
    rowQuery: jest.fn(async (sql: string, params: unknown[] = []): Promise<any> => {
      if (/et_my_case_allows|et_my_case_catalogue/.test(sql)) return { success: true, data: [{ ok: who.keys.includes(String(params[2])) }] };
      if (/"nRoleid" = \$3/.test(sql)) return { success: true, data: who.caseAdmin ? [{ '?column?': 1 }] : [] };
      if (/FROM "TeamMaster" WHERE "nTeamid"/.test(sql)) return { success: true, data: [{ nCaseid: CASE }] };
      if (/FROM "TeamMaster" WHERE "nCaseid"/.test(sql)) return { success: true, data: [{ nTeamid: TEAM_A }, { nTeamid: TEAM_B }] };
      if (/SELECT "nUserid", "nTeamid" FROM "TeamRelation"/.test(sql)) return { success: true, data: [{ nUserid: P1, nTeamid: TEAM_A }] };
      return { success: true, data: [] };
    }),
    executeRef: jest.fn(async (..._args: unknown[]) => ({ success: true, data: [[{ msg: 1, cStatus: 'ready', n: 2, e: 'p2@example.test', bReplay: false }]] } as any)),
  };

  beforeAll(async () => {
    const testing = await Test.createTestingModule({ imports: [Harness] })
      .overrideProvider(DbService).useValue(db)
      .overrideProvider(RedisDbService).useValue({ getValue: jest.fn(withActiveAccountCache(async () => JSON.stringify({ id: 'browser-1', a: who.admin }))), deleteValue: jest.fn() })
      .overrideProvider(ConfigService).useValue({ get: (key: string) => key === 'JWT_SECRET' ? SECRET : undefined })
      .overrideProvider(getRedisConnectionToken()).useValue({})
      .overrideProvider(EventLogService).useValue({ insertLog: jest.fn(async () => undefined) })
      .overrideProvider('KAFKA_SERVICE').useValue({ connect: jest.fn(), close: jest.fn(), emit: jest.fn(), send: jest.fn() })
      .compile();
    app = testing.createNestApplication({ logger: false });
    app.use(cookieParser());
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    await app.init();
  });

  afterAll(async () => { await app?.close(); });
  beforeEach(() => { jest.clearAllMocks(); });

  const call = (r: Route) => {
    const cookie = `access_token=${jwt.sign({ userId: USER, broweserId: 'browser-1' }, SECRET)}`;
    const req = r.method === 'get' ? request(app.getHttpServer()).get(r.path) : request(app.getHttpServer()).post(r.path).send(r.send ?? {});
    return req.set('Cookie', cookie);
  };

  const cases = ROUTES.flatMap(r => (Object.keys(CALLERS) as Caller[]).map(c => [r.name, c, r.allowed.includes(c), r] as const));

  it.each(cases)('%s, %s: allowed %s', async (_name, caller, allowed, route) => {
    who = CALLERS[caller];
    const res = await call(route);
    if (allowed) {
      expect(res.status).not.toBe(403);
      expect(res.status).toBeLessThan(400);
    } else {
      expect(res.status).toBe(403);
      expect(res.body).toEqual(expect.objectContaining({ message: expect.any(String) }));
      expect(db.executeRef).not.toHaveBeenCalled();
      for (const [sql] of db.rowQuery.mock.calls) expect(String(sql)).toMatch(ACCESS_CHECK);
    }
  });

  it('names the missing key for a case admin', async () => {
    who = CALLERS['case admin with View case only'];
    const res = await call(ROUTES[0]);
    expect(res.body).toEqual({ message: 'You do not have permission to create teams in this case.', cCode: 'permission_denied', cKey: PEOPLE.CREATE_TEAM });
  });

  it('covers every route of the card and every kind of caller', () => {
    expect(cases).toHaveLength(ROUTES.length * Object.keys(CALLERS).length);
  });
});
