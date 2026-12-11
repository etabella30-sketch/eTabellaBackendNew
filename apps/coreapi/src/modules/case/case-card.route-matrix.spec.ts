import { INestApplication, Module, ValidationPipe } from '@nestjs/common';
import { ConfigModule, ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import { getRedisConnectionToken } from '@nestjs-modules/ioredis';
import * as cookieParser from 'cookie-parser';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { FilesystemService } from '@app/global/utility/filesystem/filesystem.service';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { CaseModule } from './case.module';
import { AdminDashboardModule } from '../admin-dashboard/admin-dashboard.module';

/**
 * Case card plan S4 (2026-12-11): every route behind the Case card, through the production modules and their
 * middleware, against every kind of caller. A route a caller may not use is refused with 403 before any case data is
 * read or written (the only database calls are the access checks themselves). Re-adding a looser middleware to a route,
 * or dropping a check, fails here.
 */
const SECRET = 'case-card-matrix-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const CASE = '33333333-3333-4333-8333-333333333333';
const VIEW = 'case.view_case';
const EDIT = 'case.edit_case_details';

type Caller = 'super admin' | 'case admin with Edit + View' | 'case admin without keys' | 'member with View case' | 'member without View case';
const CALLERS: Record<Caller, { admin: boolean; caseAdmin: boolean; keys: string[] }> = {
  'super admin': { admin: true, caseAdmin: false, keys: [] },
  'case admin with Edit + View': { admin: false, caseAdmin: true, keys: [VIEW, EDIT] },
  'case admin without keys': { admin: false, caseAdmin: true, keys: [] },
  'member with View case': { admin: false, caseAdmin: false, keys: [VIEW] },
  'member without View case': { admin: false, caseAdmin: false, keys: [] },
};

interface Route { name: string; method: 'get' | 'post'; path: string; send?: object; allowed: Caller[] }
const SUPER: Caller[] = ['super admin'];
const ROUTES: Route[] = [
  { name: 'Create case', method: 'post', path: '/case/casebuilder', send: { cCasename: 'A v B', cCaseno: 'C1', cDesc: 'x', permission: 'N' }, allowed: SUPER },
  { name: 'Edit case details', method: 'post', path: '/case/casebuilder', send: { nCaseid: CASE, cCasename: 'A v B', cCaseno: 'C1', cDesc: 'x', permission: 'E' },
    allowed: ['super admin', 'case admin with Edit + View'] },
  { name: 'Case record (admin)', method: 'get', path: `/case/casedetail?nCaseid=${CASE}`, allowed: ['super admin', 'case admin with Edit + View'] },
  { name: 'Case record (main app)', method: 'get', path: `/case/caseinfo?nCaseid=${CASE}`,
    allowed: ['super admin', 'case admin with Edit + View', 'member with View case'] },
  { name: 'Delete case', method: 'post', path: '/case/casedelete', send: { nCaseid: CASE }, allowed: SUPER },
  { name: 'Archive / unarchive', method: 'post', path: '/admin-dashboard/updatearchiveCase', send: { nCaseid: CASE, bIsarchived: true }, allowed: SUPER },
  { name: 'RT Simulation source (read)', method: 'get', path: '/admin-dashboard/rtsimsource', allowed: SUPER },
  { name: 'RT Simulation source (set)', method: 'post', path: '/admin-dashboard/rtsimsource', send: { nCaseid: CASE, bEnabled: true }, allowed: SUPER },
  { name: 'All cases list', method: 'get', path: '/admin-dashboard/caselist?pageNumber=1&cSearch=', allowed: SUPER },
  { name: 'All cases count', method: 'get', path: '/admin-dashboard/caselistcount?cSearch=', allowed: SUPER },
  { name: 'Archived cases list', method: 'get', path: '/admin-dashboard/archiveCase?pageNumber=1&cSearch=', allowed: SUPER },
];

/** The access checks' own SQL: the key checks and the Case Admin row. Nothing else may run for a refused caller. */
const ACCESS_CHECK = /et_my_case_allows|et_my_case_catalogue|"TeamRelation"/;

@Module({ imports: [ConfigModule.forRoot({ isGlobal: true, ignoreEnvFile: true }), CaseModule, AdminDashboardModule] })
class Harness {}

describe('Case card route matrix (Case card plan S4)', () => {
  let app: INestApplication;
  let who = CALLERS['super admin'];
  const db = {
    rowQuery: jest.fn(async (sql: string, params?: unknown[]): Promise<any> => (
      /et_my_case_allows|et_my_case_catalogue/.test(sql)
        ? { success: true, data: [{ ok: who.keys.includes(String(params?.[2])) }] }
        : { success: true, data: who.caseAdmin ? [{ '?column?': 1 }] : [] })),
    executeRef: jest.fn(async (..._args: unknown[]) => ({ success: true, data: [[{ msg: 1 }], [], [], [{ nTotalCount: 0 }]] } as any)),
  };

  beforeAll(async () => {
    const testing = await Test.createTestingModule({ imports: [Harness] })
      .overrideProvider(DbService).useValue(db)
      .overrideProvider(FilesystemService).useValue({ createDirectoryHierarchy: jest.fn(async () => undefined) })
      .overrideProvider(RedisDbService).useValue({ getValue: jest.fn(withActiveAccountCache(async () => JSON.stringify({ id: 'browser-1', a: who.admin }))) })
      .overrideProvider(ConfigService).useValue({ get: (key: string) => key === 'JWT_SECRET' ? SECRET : undefined })
      .overrideProvider(getRedisConnectionToken()).useValue({})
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
      expect(db.executeRef).toHaveBeenCalled();
    } else {
      expect(res.status).toBe(403);
      expect(res.body).toEqual(expect.objectContaining({ message: expect.any(String) }));
      expect(db.executeRef).not.toHaveBeenCalled();
      for (const [sql] of db.rowQuery.mock.calls) expect(String(sql)).toMatch(ACCESS_CHECK);
    }
  });

  it('covers every route of the Case card and every kind of caller', () => {
    expect(cases).toHaveLength(ROUTES.length * Object.keys(CALLERS).length);
    expect(new Set(ROUTES.map(r => `${r.method} ${r.path.split('?')[0]}`)).size).toBe(10);
  });
});
