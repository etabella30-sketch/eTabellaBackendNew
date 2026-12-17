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
import { PermissionModule } from './permission.module';
import { TEAM_IN_CASE_SQL } from '../../services/permission/team-override-target';
import { USER_PERMISSION_TARGET_SQL } from '../../services/permission/user-override-target';
import {
  ACCESS, CASE_ADMIN_ROLE_SQL, GLOBAL_ROLE_KEYS_SQL, KEYS_GAINED_SQL, MODULE_KEYS_SQL, PERSON_DENIED_KEYS_SQL, PERSON_TARGET_SQL,
} from './access-card.middleware';

/**
 * Roles and access card (plan 2026-12-11-roles-and-access-card): every case role and permission route through the
 * production module and its middleware, against every kind of caller. A route a caller may not use is refused with 403
 * before any procedure runs; the Case Admin role is a super admin's alone, whatever keys a case admin has (R2 (a)).
 */
const SECRET = 'access-card-matrix-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const CASE = '33333333-3333-4333-8333-333333333333';
const CA_ROLE = '8632ee5c-e854-411c-b83d-c21656ad39ac';
const ROLE = 'd1d1d1d1-d1d1-4d1d-8d1d-d1d1d1d1d1d1';
const TEAM = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const P1 = 'c1c1c1c1-c1c1-4c1c-8c1c-c1c1c1c1c1c1';
const VIEW = 'case.view_case';
const VERSION = '4.0123456789abcdef0123456789abcdef';
const ALL_KEYS = [VIEW, ...Object.values(ACCESS)];

type Caller = 'super admin' | 'case admin with every key' | 'case admin with View case only' | 'case admin without keys' | 'member, not case admin';
const CALLERS: Record<Caller, { admin: boolean; caseAdmin: boolean; keys: string[] }> = {
  'super admin': { admin: true, caseAdmin: false, keys: [] },
  'case admin with every key': { admin: false, caseAdmin: true, keys: ALL_KEYS },
  'case admin with View case only': { admin: false, caseAdmin: true, keys: [VIEW] },
  'case admin without keys': { admin: false, caseAdmin: true, keys: [] },
  'member, not case admin': { admin: false, caseAdmin: false, keys: ALL_KEYS },
};

interface Route { name: string; method: 'get' | 'post'; path: string; send?: object; allowed: Caller[] }
const SUPER: Caller[] = ['super admin'];
const WRITERS: Caller[] = [...SUPER, 'case admin with every key'];
const READERS: Caller[] = [...WRITERS, 'case admin with View case only'];
const q = (more: string) => `nCaseid=${CASE}${more}`;
const ROUTES: Route[] = [
  { name: 'Roles (list)', method: 'get', path: `/permission/rolepermission?${q('')}`, allowed: READERS },
  { name: 'Role modules', method: 'get', path: `/permission/rolemodules?${q(`&nRoleid=${ROLE}`)}`, allowed: READERS },
  { name: 'Role detail', method: 'get', path: `/permission/caserole/detail?${q(`&nRoleid=${ROLE}`)}`, allowed: READERS },
  { name: 'Role coverage', method: 'get', path: `/permission/caseroles/coverage?${q('')}`, allowed: READERS },
  { name: 'Person modules', method: 'get', path: `/permission/usermodules?${q(`&nUserid=${P1}`)}`, allowed: READERS },
  { name: 'Person permissions', method: 'get', path: `/permission/usercatalogue?${q(`&nUserid=${P1}`)}`, allowed: READERS },
  { name: 'Team permissions', method: 'get', path: `/permission/teamcatalogue?${q(`&nTeamid=${TEAM}`)}`, allowed: READERS },
  { name: 'Team modules', method: 'get', path: `/permission/teammodules?${q(`&nTeamid=${TEAM}`)}`, allowed: READERS },
  { name: 'Create role (rolebuilder)', method: 'post', path: '/permission/rolebuilder', send: { nCaseid: CASE, permission: 'N', cRole: 'Junior' }, allowed: WRITERS },
  { name: 'Rename role', method: 'post', path: '/permission/rolebuilder', send: { nCaseid: CASE, permission: 'E', nRoleid: ROLE, cRole: 'Senior' }, allowed: WRITERS },
  { name: 'Remove role', method: 'post', path: '/permission/rolebuilder', send: { nCaseid: CASE, permission: 'D', nRoleid: ROLE }, allowed: WRITERS },
  { name: 'Rename the Case Admin role', method: 'post', path: '/permission/rolebuilder', send: { nCaseid: CASE, permission: 'E', nRoleid: CA_ROLE, cRole: 'Boss' }, allowed: SUPER },
  { name: 'Create role (caserole/save)', method: 'post', path: '/permission/caserole/save', send: { nCaseid: CASE, nRoleid: null, cRole: 'Junior', jOn: [VIEW] }, allowed: WRITERS },
  { name: 'Edit role permissions', method: 'post', path: '/permission/caserole/save', send: { nCaseid: CASE, nRoleid: ROLE, jOn: [VIEW], cVersion: VERSION }, allowed: WRITERS },
  { name: 'Edit the Case Admin role', method: 'post', path: '/permission/caserole/save', send: { nCaseid: CASE, nRoleid: CA_ROLE, jOn: ALL_KEYS, cVersion: VERSION }, allowed: SUPER },
  { name: 'Reset role', method: 'post', path: '/permission/caserole/reset', send: { nCaseid: CASE, nRoleid: ROLE }, allowed: WRITERS },
  { name: 'Reset the Case Admin role', method: 'post', path: '/permission/caserole/reset', send: { nCaseid: CASE, nRoleid: CA_ROLE }, allowed: SUPER },
  { name: "A person's permission", method: 'post', path: '/permission/usercatalogueoverride', send: { nCaseid: CASE, nUserid: P1, cKey: VIEW, cState: 'deny' }, allowed: WRITERS },
  { name: "A person's module (legacy)", method: 'post', path: '/permission/useroverride', send: { nCaseid: CASE, nUserid: P1, nPMid: 4, cState: 'deny' }, allowed: WRITERS },
  { name: 'Reset a person to role', method: 'post', path: '/permission/resetpermission', send: { nCaseid: CASE, nUserid: P1 }, allowed: WRITERS },
  { name: 'Reset a role (legacy)', method: 'post', path: '/permission/resetpermission', send: { nCaseid: CASE, nRoleid: ROLE }, allowed: SUPER },
  { name: "A team's permission", method: 'post', path: '/permission/teamcatalogueoverride', send: { nCaseid: CASE, nTeamid: TEAM, cKey: VIEW, cState: 'deny' }, allowed: WRITERS },
  { name: "A team's module (legacy)", method: 'post', path: '/permission/teamoverride', send: { nCaseid: CASE, nTeamid: TEAM, nPMid: 4, cState: 'deny' }, allowed: WRITERS },
  { name: 'Role status (unused)', method: 'post', path: '/permission/rolestatus', send: { nCaseid: CASE, nRoleid: ROLE, cStatus: 'A' }, allowed: SUPER },
  { name: 'User status (unused)', method: 'post', path: '/permission/usermanage', send: { nCaseid: CASE, nUserid: P1, cStatus: 'A' }, allowed: SUPER },
  { name: 'Quota (unused)', method: 'post', path: '/permission/updatequota', send: { nCaseid: CASE, nUserid: P1, nQuota: 1 }, allowed: SUPER },
  { name: 'Module (unused)', method: 'post', path: '/permission/updatemodule', send: { nCaseid: CASE, nRoleid: ROLE, nPMid: 4, bValue: true }, allowed: SUPER },
  { name: 'User permission (unused)', method: 'get', path: `/permission/userpermission?${q('')}`, allowed: SUPER },
  { name: 'Catalogue for the role pages of a case', method: 'get', path: `/permission/caserole/catalogue?${q('')}`, allowed: READERS },
];

/** The access checks' own SQL. Nothing else may run for a refused caller. */
const ACCESS_CHECK = /et_my_case_allows|"TeamRelation"|et_role_base|et_my_case_catalogue|"PermissionCatalogue"|FROM "TeamMaster" WHERE "nTeamid"|"UserMaster"/;

@Module({ imports: [ConfigModule.forRoot({ isGlobal: true, ignoreEnvFile: true }), PermissionModule] })
class Harness {}

describe('Roles and access route matrix (plan 2026-12-11-roles-and-access-card)', () => {
  let app: INestApplication;
  let who = CALLERS['super admin'];
  const db = {
    rowQuery: jest.fn(async (sql: string, params: unknown[] = []): Promise<any> => {
      if (sql === CASE_ADMIN_ROLE_SQL) return { success: true, data: [{ bCaseAdmin: String(params[0]).toLowerCase() === CA_ROLE }] };
      if ([KEYS_GAINED_SQL, GLOBAL_ROLE_KEYS_SQL, MODULE_KEYS_SQL, PERSON_DENIED_KEYS_SQL].includes(sql)) return { success: true, data: [{ aKeys: [] }] };
      if (sql === PERSON_TARGET_SQL) return { success: true, data: [{ isAdmin: false, nHere: 1, nAdmin: 0 }] };
      if (sql === TEAM_IN_CASE_SQL) return { success: true, data: [{ bTeam: true }] };
      if (sql === USER_PERMISSION_TARGET_SQL) return { success: true, data: [{ bAdmin: false, bMember: true }] };
      if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: who.keys.includes(String(params[2])) }] };
      if (/"nRoleid" = \$3 and "cStatus"/.test(sql)) return { success: true, data: who.caseAdmin ? [{ '?column?': 1 }] : [] };
      if (/FROM "TeamMaster" WHERE "nTeamid"/.test(sql)) return { success: true, data: [{ nCaseid: CASE }] };
      return { success: true, data: [] };
    }),
    executeRef: jest.fn(async (..._args: unknown[]) => ({ success: true, data: [[{ msg: 1, value: 'ok' }]] } as any)),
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

  it('names the missing key for a case admin, and the Case Admin role refusal whatever the keys', async () => {
    who = CALLERS['case admin with View case only'];
    expect((await call(ROUTES[8])).body).toEqual({ message: 'You do not have permission to create or copy roles in this case.', cCode: 'permission_denied', cKey: ACCESS.CREATE_ROLE });
    who = CALLERS['case admin with every key'];
    expect((await call(ROUTES[14])).body).toEqual({ message: 'Only a super admin can give the Case Admin role or change it.', cCode: 'case_admin_role' });
  });

  it('covers every route of the card and every kind of caller', () => {
    expect(cases).toHaveLength(ROUTES.length * Object.keys(CALLERS).length);
  });
});
