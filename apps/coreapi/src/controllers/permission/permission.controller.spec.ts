import { INestApplication, Module, ValidationPipe } from '@nestjs/common';
import { PERMISSIONLIST_ACTIVE_ROW_SQL } from '../../services/permission/permission/permission.service';
import { ConfigModule, ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import { getRedisConnectionToken } from '@nestjs-modules/ioredis';
import { DocumentBuilder, SwaggerModule } from '@nestjs/swagger';
import * as cookieParser from 'cookie-parser';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { PermissionModule } from '../../modules/permission/permission.module';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { CASE_ADMIN_ROLE_SQL, KEYS_GAINED_SQL, ROLE_KEYS_SQL } from '../../modules/permission/role-grant-guard';
import { GLOBAL_ROLE_KEYS_SQL, MODULE_KEYS_SQL, PERSON_DENIED_KEYS_SQL, PERSON_TARGET_SQL } from '../../modules/permission/access-card.middleware';
import { TEAM_CASE_SQL } from '../../services/team/team-case-scope';

const SECRET = 'permission-wiring-test-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const FORGED = '22222222-2222-4222-8222-222222222222';
const CASE = '33333333-3333-4333-8333-333333333333';
const ROLE = '44444444-4444-4444-8444-444444444444';
const COPY = '55555555-5555-4555-8555-555555555555';
const TARGET = '66666666-6666-4666-8666-666666666666';
/** Migration D: the answer while a global role change holds the global roles key (a normal answer, not an error). */
const BUSY = { msg: -1, value: 'Roles are being updated, try again' };

@Module({ imports: [ConfigModule.forRoot({ isGlobal: true, ignoreEnvFile: true }), PermissionModule] })
class ProductionPermissionHarness {}

describe('production PermissionModule access control', () => {
  let app: INestApplication;
  let caseAdmin = false;
  // Redis session flag `a` = super admin (UserMaster.isAdmin), read by JwtMiddleware into req.isAdmin.
  let superAdmin = false;
  /**
   * The database's answer to the access checks. Roles and access card (2026-12-11): a case admin holds every key, only
   * the Case Admin role is the Case Admin role, a change adds no key they lack, the person is an ordinary member and the
   * team is in CASE (access-card.route-matrix.spec.ts covers the refusals); anything else is the Case Admin row, as before.
   */
  const rowAnswer = async (sql: string, params: unknown[] = []) => {
    if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: caseAdmin }] };
    if (sql === CASE_ADMIN_ROLE_SQL) return { success: true, data: [{ bCaseAdmin: String(params[0]).toLowerCase() === '8632ee5c-e854-411c-b83d-c21656ad39ac' }] };
    if ([KEYS_GAINED_SQL, ROLE_KEYS_SQL, GLOBAL_ROLE_KEYS_SQL, MODULE_KEYS_SQL, PERSON_DENIED_KEYS_SQL].includes(sql)) return { success: true, data: [{ aKeys: [] }] };
    if (sql === PERSON_TARGET_SQL) return { success: true, data: [{ isAdmin: false, nHere: 1, nAdmin: 0 }] };
    if (sql === TEAM_CASE_SQL) return { success: true, data: [{ nCaseid: CASE }] };
    return { success: true, data: caseAdmin ? [{ '?column?': 1 }] : [] };
  };
  const db = {
    rowQuery: jest.fn(rowAnswer),
    executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1 }]] } as any)),
  };

  beforeAll(async () => {
    const testing = await Test.createTestingModule({ imports: [ProductionPermissionHarness] })
      .overrideProvider(DbService).useValue(db)
      .overrideProvider(RedisDbService).useValue({ getValue: jest.fn(withActiveAccountCache(async () => JSON.stringify({ id: 'browser-1', a: superAdmin }))) })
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
  beforeEach(() => {
    caseAdmin = false; superAdmin = false;
    // mockReset: an answer queued by a test that was refused before the database is not left for the next one.
    db.rowQuery.mockReset(); db.rowQuery.mockImplementation(rowAnswer as never); db.executeRef.mockClear();
  });
  const token = () => jwt.sign({ userId: USER, broweserId: 'browser-1' }, SECRET);

  it('denies a non-admin permission change before running a write', async () => {
    const res = await request(app.getHttpServer()).post('/permission/resetpermission')
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, nMasterid: FORGED });
    expect(res.status).toBe(403);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.any(String), expect.arrayContaining([CASE, USER]));
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('allows a case admin and uses the authenticated user as actor', async () => {
    caseAdmin = true;
    // TARGET is an ordinary member of CASE for the service's own person check (no Case Admin among the case's admins).
    db.rowQuery.mockImplementation((async (sql: string, params: unknown[]) => {
      if (/"bMember"/.test(sql)) return { success: true, data: [{ bAdmin: false, bMember: true }] };
      if (/"nRoleid" = \$2/.test(sql)) return { success: true, data: [] };
      return rowAnswer(sql, params);
    }) as never);
    const res = await request(app.getHttpServer()).post('/permission/resetpermission')
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, nUserid: TARGET, nMasterid: FORGED });
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ msg: 1 });
    expect(db.executeRef).toHaveBeenCalledWith('pm_reset_permission', expect.objectContaining({ nCaseid: CASE, nUserid: TARGET, nMasterid: USER }));
  });

  // Roles and access card (2026-12-11): a reset that names no person (a role, or nothing) is a super admin's alone.
  it('refuses a case admin a reset that names no person, before any write', async () => {
    caseAdmin = true;
    for (const body of [{ nCaseid: CASE }, { nCaseid: CASE, nRoleid: ROLE }]) {
      const res = await request(app.getHttpServer()).post('/permission/resetpermission')
        .set('Cookie', `access_token=${token()}`).send({ ...body, nMasterid: FORGED });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'Only a super admin can reset a role this way.', cCode: 'permission_denied' });
    }
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  // Task 27 I2: the controller hands the request to the service, so only a super admin deactivates another Case Admin.
  // Roles and access card (2026-12-11): no screen uses usermanage or rolestatus; they are now a super admin's alone, so a
  // case admin is refused by the super admin check before the I2 look-up (the service's I2 check stays behind it).
  describe('POST permission/usermanage and rolestatus on a Case Admin (Task 27 I2)', () => {
    const CASE_ADMIN_ROLE = '8632ee5c-e854-411c-b83d-c21656ad39ac';
    const post = (path: string, body: object) => request(app.getHttpServer()).post(path)
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, nMasterid: FORGED, ...body });

    it('refuses a case admin who deactivates another case admin, before any write', async () => {
      caseAdmin = true;
      const res = await post('/permission/usermanage', { nUserid: TARGET, cStatus: 'I' });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'Admin rights required' });
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a case admin who deactivates the Case Admin role while another case admin holds it', async () => {
      caseAdmin = true;
      const res = await post('/permission/rolestatus', { nRoleid: CASE_ADMIN_ROLE, cStatus: 'I' });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'Admin rights required' });
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('lets a super admin deactivate a case admin', async () => {
      superAdmin = true;
      const res = await post('/permission/usermanage', { nUserid: TARGET, cStatus: 'I' });
      expect(res.status).toBe(201);
      expect(db.executeRef).toHaveBeenCalledWith('pm_user_statusmanage', expect.objectContaining({ nUserid: TARGET, nMasterid: USER }));
    });
  });

  it('lets a signed-in non-admin read their own case permissions', async () => {
    const res = await request(app.getHttpServer()).get('/permission/casepermission')
      .query({ nCaseid: CASE, nMasterid: FORGED }).set('Cookie', `access_token=${token()}`);
    expect(res.status).toBe(200);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).toHaveBeenCalledWith('pm_get_case_permission', expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
  });

  it("returns permissionlist's jEnforced untouched, to any signed-in user, for the caller only", async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, jPermission: ['RT'], jEnforced: ['RT', 'WS'] }]] });
    db.rowQuery.mockResolvedValueOnce({ success: true, data: [{ '?column?': 1 }] } as never); // N3: the caller's active row
    const res = await request(app.getHttpServer()).get('/permission/permissionlist')
      .query({ nCaseid: CASE, nMasterid: FORGED }).set('Cookie', `access_token=${token()}`);
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ msg: 1, jPermission: ['RT'], jEnforced: ['RT', 'WS'] });
    // Task 30 fix round 2 (N3): one active-row look-up, for the verified caller (never the forged nMasterid).
    expect(db.rowQuery.mock.calls).toEqual([[PERMISSIONLIST_ACTIVE_ROW_SQL, [CASE, USER]]]);
    expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
  });

  it('Task 30 fix round 2 (N3): a caller with no active row gets jPermission null, the removed-person answer', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, jPermission: ['RT'], jEnforced: ['RT', 'WS'] }]] });
    db.rowQuery.mockResolvedValueOnce({ success: true, data: [] } as never);
    const res = await request(app.getHttpServer()).get('/permission/permissionlist')
      .query({ nCaseid: CASE }).set('Cookie', `access_token=${token()}`);
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ msg: 1, jPermission: null, jEnforced: ['RT', 'WS'] });
  });

  // 2026-12-11a: the caller's own admin scope. Any signed-in user may ask; the answer is about the token's user only.
  describe('GET permission/myadmin and permission/mycatalogue (the caller only, 2026-12-11a)', () => {
    const get = (path: string, query: object) => request(app.getHttpServer()).get(path)
      .query(query).set('Cookie', `access_token=${token()}`);
    const MY_ADMIN = { msg: 1, bSuper: false, jCases: [{ nCaseid: CASE, cCasename: 'A', nUsers: 2, nTeams: 1, jTeams: [] }] };
    const MY_CATALOGUE = { msg: 1, bSuper: false, bCaseAdmin: true, jOn: ['case.view_case', 'case.edit_case_details'] };

    it('refuses an unsigned call before any database call', async () => {
      for (const path of ['/permission/myadmin', '/permission/mycatalogue']) {
        const res = await request(app.getHttpServer()).get(path).query({ nCaseid: CASE });
        expect(res.status).toBe(403);
      }
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('myadmin: answers for the token user only, never a forged nMasterid, with no case-admin look-up', async () => {
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[MY_ADMIN]] });
      const res = await get('/permission/myadmin', { nMasterid: FORGED });
      expect(res.status).toBe(200);
      expect(res.body).toEqual(MY_ADMIN);
      expect(db.executeRef.mock.calls).toEqual([['pm_my_admin', { nMasterid: USER }]]);
      expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('myadmin: refuses any other parameter (strict), before the database', async () => {
      const res = await get('/permission/myadmin', { nCaseid: CASE });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('myadmin: a failed call answers the failure shape without database text', async () => {
      db.executeRef.mockResolvedValueOnce({ success: false, error: { message: 'relation secret does not exist' } });
      const res = await get('/permission/myadmin', {});
      expect(res.status).toBe(200);
      expect(res.body).toEqual({ msg: -1, value: 'Failed to fetch' });
    });

    it('mycatalogue: the keys on for the token user in nCaseid, never a forged nMasterid, with no case-admin look-up', async () => {
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[MY_CATALOGUE]] });
      const res = await get('/permission/mycatalogue', { nCaseid: CASE, nMasterid: FORGED });
      expect(res.status).toBe(200);
      expect(res.body).toEqual(MY_CATALOGUE);
      expect(db.executeRef.mock.calls).toEqual([['pm_my_catalogue', { nCaseid: CASE, nMasterid: USER }]]);
      expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it("mycatalogue: passes the function's own refusal on as a normal answer", async () => {
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Not in case' }]] });
      const res = await get('/permission/mycatalogue', { nCaseid: CASE });
      expect(res.status).toBe(200);
      expect(res.body).toEqual({ msg: -1, value: 'Not in case' });
    });

    it('mycatalogue: refuses a missing, malformed or listed case id and any other parameter, before the database', async () => {
      for (const query of [{}, { nCaseid: 'not-a-uuid' }, { nCaseid: [CASE, CASE] }, { nCaseid: CASE, nUserid: TARGET }]) {
        const res = await get('/permission/mycatalogue', query);
        expect(res.status).toBe(400);
      }
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('mycatalogue: a failed call answers the failure shape without database text', async () => {
      db.executeRef.mockResolvedValueOnce({ success: false, error: { message: 'relation secret does not exist' } });
      const res = await get('/permission/mycatalogue', { nCaseid: CASE });
      expect(res.body).toEqual({ msg: -1, value: 'Failed to fetch' });
    });
  });

  describe('POST permission/rolebuilder (case admin of nCaseid)', () => {
    const create = { nCaseid: CASE, permission: 'N', cRole: 'Junior Counsel', nCopyRoleid: COPY };
    const post = (body: object) => request(app.getHttpServer()).post('/permission/rolebuilder')
      .set('Cookie', `access_token=${token()}`).send(body);

    it('refuses an unsigned call before any lookup', async () => {
      const res = await request(app.getHttpServer()).post('/permission/rolebuilder').send(create);
      expect(res.status).toBe(403);
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a member who is not case admin of the nCaseid in the body, before any write', async () => {
      const res = await post({ ...create, nMasterid: FORGED });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'Case Admin rights required' });
      expect(db.rowQuery).toHaveBeenCalledWith(expect.any(String), expect.arrayContaining([CASE, USER]));
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('lets a case admin create a role; the actor is the signed-in user, never a forged one', async () => {
      caseAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Created', nRoleid: ROLE, nUsers: 0 }]] });
      const res = await post({ ...create, nMasterid: FORGED });
      expect(res.status).toBe(201);
      expect(res.body).toEqual({ msg: 1, value: 'Created', nRoleid: ROLE, nUsers: 0 });
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('case_rolebuilder', { ...create, nMasterid: USER });
    });

    it('lets a super admin rename and remove without a case-admin lookup, and returns refusals as values', async () => {
      superAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Renamed', nRoleid: ROLE, nUsers: 1 }]] });
      expect((await post({ nCaseid: CASE, permission: 'E', nRoleid: ROLE, cRole: 'Senior Counsel' })).body)
        .toEqual({ msg: 1, value: 'Renamed', nRoleid: ROLE, nUsers: 1 });
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Role has users', nRoleid: ROLE, nUsers: 1 }]] });
      const removed = await post({ nCaseid: CASE, permission: 'D', nRoleid: ROLE });
      expect(removed.status).toBe(201);
      expect(removed.body).toEqual({ msg: -1, value: 'Role has users', nRoleid: ROLE, nUsers: 1 });
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).toHaveBeenLastCalledWith('case_rolebuilder', { nCaseid: CASE, permission: 'D', nRoleid: ROLE, nMasterid: USER });
    });

    it('accepts a 50-character name', async () => {
      superAdmin = true;
      expect((await post({ ...create, cRole: 'x'.repeat(50) })).status).toBe(201);
    });

    it.each([
      ["an action other than 'N', 'E' or 'D'", { permission: 'X' }],
      ['no action', { permission: undefined }],
      ['a name longer than 50 characters', { cRole: 'x'.repeat(51) }],
      ['a name that is not text', { cRole: 5 }],
      ['a case id that is not a UUID', { nCaseid: 'case-1' }],
      ['no case id', { nCaseid: undefined }],
      ['a role id that is not a UUID', { nRoleid: '7' }],
      ['an empty role id', { nRoleid: '' }],
      ['a copy-source id that is not a UUID', { nCopyRoleid: "x'; DROP TABLE" }],
      ['a field the route does not know', { nUserid: ROLE }],
    ])('refuses %s with a 400 before the database (as a super admin)', async (_label, change) => {
      superAdmin = true;
      const res = await post({ ...create, ...change });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('reports a database failure in the failure shape', async () => {
      superAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'down' });
      expect((await post(create)).body).toEqual({ msg: -1, value: 'Failed', error: 'down' });
    });

    it('passes the busy row on as a normal 201 answer, and answers a thrown 55P03 the same way without database text', async () => {
      caseAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ ...BUSY }]] });
      const busy = await post(create);
      expect(busy.status).toBe(201);
      expect(busy.body).toEqual(BUSY);
      db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '55P03', message: 'could not obtain lock on row in relation "RoleMaster"' } });
      const thrown = await post(create);
      expect(thrown.status).toBe(201);
      expect(thrown.body).toEqual(BUSY);
      expect(thrown.text).not.toContain('RoleMaster');
    });
  });

  // The case role flow (2026-12-10): the roles of one case against the catalogue. Case admin of nCaseid
  // (CaseAdminMiddleware) or super admin, exactly as permission/rolebuilder.
  describe('case role routes (GET caserole/detail, caseroles/coverage; POST caserole/save): case admin of nCaseid', () => {
    const VERSION = '2.' + '0123456789abcdef'.repeat(2);
    const SAVE = {
      nCaseid: CASE, nRoleid: ROLE, cRole: 'Paralegal', jOn: ['case.view_case', 'exp.marked_pdf'], cPurpose: 'Prepares bundles',
      cAppliesTo: 'case', cVersion: VERSION,
    };
    const get = (path: string, query: object) => request(app.getHttpServer()).get(path).query(query)
      .set('Cookie', `access_token=${token()}`);
    const save = (body: object) => request(app.getHttpServer()).post('/permission/caserole/save')
      .set('Cookie', `access_token=${token()}`).send(body);

    it('refuses an unsigned call on each route before any lookup', async () => {
      expect((await request(app.getHttpServer()).get('/permission/caserole/detail').query({ nCaseid: CASE, nRoleid: ROLE })).status).toBe(403);
      expect((await request(app.getHttpServer()).get('/permission/caseroles/coverage').query({ nCaseid: CASE })).status).toBe(403);
      expect((await request(app.getHttpServer()).post('/permission/caserole/save').send(SAVE)).status).toBe(403);
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a member who is not case admin of the nCaseid sent, on each route, before the database function', async () => {
      for (const res of [
        await get('/permission/caserole/detail', { nCaseid: CASE, nRoleid: ROLE, nMasterid: FORGED }),
        await get('/permission/caseroles/coverage', { nCaseid: CASE, nMasterid: FORGED }),
        await save({ ...SAVE, nMasterid: FORGED }),
      ]) {
        expect(res.status).toBe(403);
        expect(res.body).toEqual({ message: 'Case Admin rights required' });
      }
      // The look-up is for the signed-in user in the case sent, never the forged actor.
      expect(db.rowQuery).toHaveBeenCalledTimes(3);
      for (const call of db.rowQuery.mock.calls as unknown as [string, unknown[]][]) {
        expect(call[1]).toEqual(expect.arrayContaining([CASE, USER]));
        expect(call[1]).not.toContain(FORGED);
      }
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('GET caserole/detail: a case admin gets the row; the actor is the signed-in user, never a forged one', async () => {
      caseAdmin = true;
      const row = {
        msg: 1, value: 'Detail', nCaseid: CASE, nRoleid: ROLE, cRole: 'Witness', bDefault: true, bCustom: false, nBaseRoleid: ROLE,
        cPurpose: null, cAppliesTo: 'party', nBasedOnRoleid: null, jOn: ['case.view_case'], jRoleOn: ['case.view_case'], cVersion: VERSION,
      };
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
      const res = await get('/permission/caserole/detail', { nCaseid: CASE, nRoleid: ROLE, nMasterid: FORGED });
      expect(res.status).toBe(200);
      expect(res.body).toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('case_role_detail', { nCaseid: CASE, nRoleid: ROLE, nMasterid: USER });
    });

    it('GET caseroles/coverage: a case admin gets the rows; a refusal row is { msg -1, value }', async () => {
      caseAdmin = true;
      const rows = [{ nRoleid: ROLE, cHeading: 'Case', nOn: 2 }];
      db.executeRef.mockResolvedValueOnce({ success: true, data: [rows] });
      const res = await get('/permission/caseroles/coverage', { nCaseid: CASE, nMasterid: FORGED });
      expect(res.status).toBe(200);
      expect(res.body).toEqual(rows);
      expect(db.executeRef).toHaveBeenCalledWith('case_role_coverage', { nCaseid: CASE, nMasterid: USER });
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
      expect((await get('/permission/caseroles/coverage', { nCaseid: CASE })).body).toEqual({ msg: -1, value: 'Not allowed' });
    });

    it('a super admin reaches all three without a case-admin look-up', async () => {
      superAdmin = true;
      expect((await get('/permission/caserole/detail', { nCaseid: CASE, nRoleid: ROLE })).status).toBe(200);
      expect((await get('/permission/caseroles/coverage', { nCaseid: CASE })).status).toBe(200);
      expect((await save(SAVE)).status).toBe(201);
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef.mock.calls.map((c) => c[0])).toEqual(['case_role_detail', 'case_role_coverage', 'case_role_save']);
    });

    it('POST caserole/save: a case admin saves; the nine keys go with the signed-in user, names trimmed', async () => {
      caseAdmin = true;
      const row = { msg: 1, value: 'Saved', nRoleid: ROLE, cVersion: '3.' + 'a'.repeat(32) };
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
      const res = await save({ ...SAVE, nBasedOnRoleid: COPY, cRole: '  Paralegal  ', cPurpose: ' Prepares bundles ', nMasterid: FORGED });
      expect(res.status).toBe(201);
      expect(res.body).toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('case_role_save', { ...SAVE, nBasedOnRoleid: COPY, nMasterid: USER });
    });

    it('POST caserole/save: a Blank create (nRoleid null, nBasedOnRoleid null, no cVersion) sends nBasedOnRoleid null and no nRoleid', async () => {
      caseAdmin = true;
      const res = await save({ nCaseid: CASE, nRoleid: null, cRole: 'Clerk', nBasedOnRoleid: null, jOn: [], cAppliesTo: 'teams' });
      expect(res.status).toBe(201);
      expect(db.executeRef.mock.calls[0][0]).toBe('case_role_save');
      expect(db.executeRef.mock.calls[0][1]).toStrictEqual({ nCaseid: CASE, cRole: 'Clerk', nBasedOnRoleid: null, jOn: [], cAppliesTo: 'teams', nMasterid: USER });
    });

    it('POST caserole/save: an edit with only nRoleid, jOn and cVersion sends no c key', async () => {
      caseAdmin = true;
      const res = await save({ nCaseid: CASE, nRoleid: ROLE, jOn: [], cVersion: VERSION });
      expect(res.status).toBe(201);
      expect(db.executeRef.mock.calls[0][1]).toStrictEqual({ nCaseid: CASE, nRoleid: ROLE, jOn: [], cVersion: VERSION, nMasterid: USER });
    });

    it.each([
      ['sessions'], ['case'], ['party'], ['teams'],
    ])('POST caserole/save accepts cAppliesTo %s', async (cAppliesTo) => {
      superAdmin = true;
      expect((await save({ ...SAVE, cAppliesTo })).status).toBe(201);
    });

    it('POST caserole/save accepts 185 distinct jOn entries and a 10-digit revision', async () => {
      superAdmin = true;
      expect((await save({ ...SAVE, jOn: Array.from({ length: 185 }, (_v, i) => `case.k${i}`) })).status).toBe(201);
      expect((await save({ ...SAVE, cVersion: '1234567890.' + 'f'.repeat(32) })).status).toBe(201);
    });

    it.each([
      ['no case id', { nCaseid: undefined }],
      ['a case id that is not a UUID', { nCaseid: 'case-1' }],
      ['an unknown body key', { nTeamid: COPY }],
      ['a jOn entry that is SQL', { jOn: ['DROP TABLE'] }],
      ['a jOn entry with a capital', { jOn: ['Case.view'] }],
      ['a jOn entry without a prefix', { jOn: ['view_case'] }],
      ['a jOn entry of 45 characters after the dot', { jOn: ['case.' + 'a'.repeat(45)] }],
      ['a jOn entry that is not text', { jOn: [5] }],
      ['jOn as text', { jOn: 'case.view_case' }],
      ['no jOn', { jOn: undefined }],
      ['a null jOn', { jOn: null }],
      ['186 jOn entries', { jOn: Array.from({ length: 186 }, (_v, i) => `case.k${i}`) }],
      ['a duplicate jOn entry', { jOn: ['case.view_case', 'case.view_case'] }],
      ['cAppliesTo all', { cAppliesTo: 'all' }],
      ['cPurpose of 201 characters', { cPurpose: 'p'.repeat(201) }],
      ['an empty cRole', { cRole: '   ' }],
      ['cRole of 51 characters', { cRole: 'r'.repeat(51) }],
      ['cVersion abc', { cVersion: 'abc' }],
      ['a global role version (4.2)', { cVersion: '4.2' }],
      ['cVersion with a capital hex digit', { cVersion: '2.' + 'A'.repeat(32) }],
      ['cVersion with 31 hex digits', { cVersion: '2.' + 'a'.repeat(31) }],
      ['cVersion with an 11-digit revision', { cVersion: '12345678901.' + 'a'.repeat(32) }],
      ['an nRoleid that is not a UUID', { nRoleid: 'role-1' }],
      ['an nBasedOnRoleid that is not a UUID', { nBasedOnRoleid: "x'; DROP TABLE" }],
    ])('POST caserole/save refuses %s with a 400 before the database (as a super admin)', async (_label, change) => {
      superAdmin = true;
      const res = await save({ ...SAVE, ...change });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it.each([
      ['detail without a role id', '/permission/caserole/detail', { nCaseid: CASE }],
      ['detail with a role id that is not a UUID', '/permission/caserole/detail', { nCaseid: CASE, nRoleid: 'x' }],
      ['detail without a case id', '/permission/caserole/detail', { nRoleid: ROLE }],
      ['detail with an unknown key', '/permission/caserole/detail', { nCaseid: CASE, nRoleid: ROLE, nUserid: COPY }],
      ['coverage without a case id', '/permission/caseroles/coverage', {}],
      ['coverage with a case id that is not a UUID', '/permission/caseroles/coverage', { nCaseid: 'case-1' }],
      ['coverage with an unknown key', '/permission/caseroles/coverage', { nCaseid: CASE, nRoleid: ROLE }],
    ])('GET refuses %s with a 400 before the database (as a super admin)', async (_label, path, query) => {
      superAdmin = true;
      expect((await get(path, query)).status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('POST caserole/save answers a thrown 55P03 and a deadlock with the busy row, without database text', async () => {
      caseAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '55P03', message: 'could not obtain lock on row in relation "RoleMaster"' } });
      const busy = await save(SAVE);
      expect(busy.status).toBe(201);
      expect(busy.body).toEqual(BUSY);
      expect(busy.text).not.toContain('RoleMaster');
      db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '40P01', message: 'deadlock detected' } });
      const deadlock = await save(SAVE);
      expect(deadlock.body).toEqual(BUSY);
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'relation "CaseRoleRevision" does not exist' });
      const failed = await save(SAVE);
      expect(failed.body).toEqual({ msg: -1, value: 'Failed' });
      expect(failed.text).not.toContain('CaseRoleRevision');
    });
  });

  // 2026-12-10b (addendum of the case role flow): "Reset to default" of one role in one case, all 185 permissions.
  describe('POST permission/caserole/reset: case admin of nCaseid, body { nCaseid, nRoleid } only', () => {
    const RESET = { nCaseid: CASE, nRoleid: ROLE };
    const reset = (body: object) => request(app.getHttpServer()).post('/permission/caserole/reset')
      .set('Cookie', `access_token=${token()}`).send(body);

    it('refuses an unsigned call before any lookup', async () => {
      const res = await request(app.getHttpServer()).post('/permission/caserole/reset').send(RESET);
      expect(res.status).toBe(403);
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a member who is not case admin of the nCaseid sent, before the database function; the look-up is for the signed-in user', async () => {
      const res = await reset({ ...RESET, nMasterid: FORGED });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'Case Admin rights required' });
      expect(db.rowQuery).toHaveBeenCalledTimes(1);
      const call = db.rowQuery.mock.calls[0] as unknown as [string, unknown[]];
      expect(call[1]).toEqual(expect.arrayContaining([CASE, USER]));
      expect(call[1]).not.toContain(FORGED);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('a case admin resets; exactly nCaseid, nRoleid and the signed-in user go to et_case_role_reset, never a forged actor', async () => {
      caseAdmin = true;
      const row = { msg: 1, value: 'Reset', nRoleid: ROLE, cVersion: '4.' + 'b'.repeat(32) };
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
      const res = await reset({ ...RESET, nMasterid: FORGED });
      expect(res.status).toBe(201);
      expect(res.body).toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef.mock.calls[0][0]).toBe('case_role_reset');
      expect(db.executeRef.mock.calls[0][1]).toStrictEqual({ nCaseid: CASE, nRoleid: ROLE, nMasterid: USER });
    });

    it('a super admin resets without a case-admin look-up', async () => {
      superAdmin = true;
      expect((await reset(RESET)).status).toBe(201);
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef.mock.calls.map((c) => c[0])).toEqual(['case_role_reset']);
    });

    it('passes a refusal row on as it came (Role not found, nothing written by the function)', async () => {
      caseAdmin = true;
      const refusal = { msg: -1, value: 'Role not found', nRoleid: ROLE, cVersion: null };
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[refusal]] });
      const res = await reset(RESET);
      expect(res.status).toBe(201);
      expect(res.body).toEqual(refusal);
    });

    it.each([
      ['no case id', { nCaseid: undefined }],
      ['a case id that is not a UUID', { nCaseid: 'case-1' }],
      ['no role id', { nRoleid: undefined }],
      ['a null role id', { nRoleid: null }],
      ['a role id that is not a UUID', { nRoleid: "x'; DROP TABLE" }],
      ['a jOn', { jOn: ['case.view_case'] }],
      ['a cVersion', { cVersion: '2.' + 'a'.repeat(32) }],
      ['an nUserid (the person reset is permission/resetpermission)', { nUserid: COPY }],
      ['an unknown body key', { nTeamid: COPY }],
    ])('refuses %s with a 400 before the database (as a super admin)', async (_label, change) => {
      superAdmin = true;
      const res = await reset({ ...RESET, ...change });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('is POST only: a GET is not a route', async () => {
      superAdmin = true;
      const res = await request(app.getHttpServer()).get('/permission/caserole/reset').query(RESET).set('Cookie', `access_token=${token()}`);
      expect(res.status).toBe(404);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('answers a thrown 55P03 and a deadlock with the busy row, and any other failure with Failed, without database text', async () => {
      caseAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '55P03', message: 'could not obtain lock on row in relation "RolePermission"' } });
      const busy = await reset(RESET);
      expect(busy.status).toBe(201);
      expect(busy.body).toEqual(BUSY);
      expect(busy.text).not.toContain('RolePermission');
      db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '40P01', message: 'deadlock detected' } });
      expect((await reset(RESET)).body).toEqual(BUSY);
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'relation "CaseRoleLog" does not exist' });
      const failed = await reset(RESET);
      expect(failed.body).toEqual({ msg: -1, value: 'Failed' });
      expect(failed.text).not.toContain('CaseRoleLog');
    });
  });

  // Roles and access card (2026-12-11): the role branch of resetpermission and updatemodule are a super admin's alone.
  describe('POST permission/resetpermission and permission/updatemodule (super admin): the busy answer', () => {
    const reset = { nCaseid: CASE, nRoleid: ROLE };
    const toggle = { nCaseid: CASE, nRoleid: ROLE, nPMid: 3, bValue: true };
    const post = (path: string, body: object) => request(app.getHttpServer()).post(path)
      .set('Cookie', `access_token=${token()}`).send(body);

    it("resetpermission passes et_pm_reset_permission's busy row on as a normal 201 answer", async () => {
      superAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ ...BUSY }]] });
      const res = await post('/permission/resetpermission', reset);
      expect(res.status).toBe(201);
      expect(res.body).toEqual(BUSY);
    });

    it.each([
      ['/permission/resetpermission', reset, 'pm_reset_permission'],
      ['/permission/updatemodule', toggle, 'pm_update_modules'],
    ])("%s answers the seed's 55P03 (its message, or the error object) as the busy answer, never database text", async (path, body, fn) => {
      superAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'Roles are being updated, try again' });
      const message = await post(path, body);
      expect(message.status).toBe(201);
      expect(message.body).toEqual(BUSY);
      db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '55P03', message: 'Roles are being updated, try again', where: 'PL/pgSQL function et_case_seed_default_roles(uuid)' } });
      const thrown = await post(path, body);
      expect(thrown.status).toBe(201);
      expect(thrown.body).toEqual(BUSY);
      expect(thrown.text).not.toContain('et_case_seed_default_roles');
      expect(db.executeRef).toHaveBeenCalledWith(fn, expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
    });
  });

  describe('GET / POST permission/enforcement (super admin only)', () => {
    const list = () => request(app.getHttpServer()).get('/permission/enforcement').set('Cookie', `access_token=${token()}`);
    const set = (body: object) => request(app.getHttpServer()).post('/permission/enforcement')
      .set('Cookie', `access_token=${token()}`).send(body);

    it('refuses unsigned calls', async () => {
      expect((await request(app.getHttpServer()).get('/permission/enforcement')).status).toBe(403);
      expect((await request(app.getHttpServer()).post('/permission/enforcement').send({ nPMid: 1, bEnforce: true })).status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a non-admin with the super-admin check, not the case-admin one', async () => {
      const read = await list();
      expect(read.status).toBe(403);
      expect(read.body).toEqual({ message: 'Admin rights required' });
      const write = await set({ nPMid: 1, bEnforce: true });
      expect(write.status).toBe(403);
      expect(write.body).toEqual({ message: 'Admin rights required' });
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a case admin who names their own case', async () => {
      caseAdmin = true;
      expect((await list().query({ nCaseid: CASE })).status).toBe(403);
      expect((await set({ nPMid: 1, bEnforce: true, nCaseid: CASE })).status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('lists the switches for a super admin, as the signed-in user', async () => {
      superAdmin = true;
      const rows = [{ nPMid: 1, cModule: 'Realtime', cType: 'RT', bEnforce: false, nBlocked: 2 }];
      db.executeRef.mockResolvedValueOnce({ success: true, data: [rows] });
      const res = await list().query({ nMasterid: FORGED });
      expect(res.status).toBe(200);
      expect(res.body).toEqual(rows);
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).toHaveBeenCalledWith('pm_enforcement_list', { nMasterid: USER });
    });

    it('sets a switch for a super admin: a forged nMasterid in the body is replaced by the token user', async () => {
      superAdmin = true;
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Updated' }]] });
      const res = await set({ nPMid: 3, bEnforce: false, nMasterid: FORGED });
      expect(res.status).toBe(201);
      expect(res.body).toEqual({ msg: 1, value: 'Updated' });
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('pm_enforcement_set', { nPMid: 3, bEnforce: false, nMasterid: USER });
    });

    it.each([
      ['bEnforce as text', { bEnforce: 'true' }],
      ['bEnforce as a number', { bEnforce: 1 }],
      ['no bEnforce', { bEnforce: undefined }],
      ['nPMid 0', { nPMid: 0 }],
      ['nPMid 1000', { nPMid: 1000 }],
      ['a fractional nPMid', { nPMid: 1.5 }],
      ['nPMid as text', { nPMid: '3' }],
      ['no nPMid', { nPMid: undefined }],
      ['a field the route does not know', { nCaseid: CASE }],
    ])('refuses %s with a 400 before the database', async (_label, change) => {
      superAdmin = true;
      const res = await set({ nPMid: 3, bEnforce: true, ...change });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('accepts nPMid 1 and 999', async () => {
      superAdmin = true;
      expect((await set({ nPMid: 1, bEnforce: true })).status).toBe(201);
      expect((await set({ nPMid: 999, bEnforce: true })).status).toBe(201);
    });

    it('refuses an unknown query key on the list', async () => {
      superAdmin = true;
      expect((await list().query({ nCaseid: CASE })).status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });
  });

  describe('global roles and users with their roles (super admin only, owner decision D5)', () => {
    type Route = { method: 'get' | 'post'; path: string; input: Record<string, unknown> };
    const SAVE = { nRoleid: ROLE, cRole: 'Paralegal', nBasedOnRoleid: COPY, jOn: ['case.view_case', 'exp.marked_pdf'], cPurpose: 'Prepares bundles', cAppliesTo: 'case', cVersion: '4.2' };
    const ROUTES: Route[] = [
      { method: 'get', path: '/permission/globalroles', input: {} },
      { method: 'post', path: '/permission/globalrole', input: { permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY, jDenied: [5, 15] } },
      { method: 'post', path: '/permission/globalrole/template', input: { nRoleid: ROLE, jDenied: [1, 16] } },
      { method: 'get', path: '/permission/globalrole/apply-preview', input: { nRoleid: ROLE } },
      { method: 'post', path: '/permission/globalrole/apply', input: { nRoleid: ROLE, nVersion: '42', nCases: 3, nPeople: 7, nPeopleDisabled: 1 } },
      { method: 'get', path: '/permission/userroles', input: { cSearch: 'ada', pageNumber: '1', pageSize: '20' } },
      { method: 'post', path: '/permission/userrole', input: { nUserid: TARGET, nCaseid: CASE, nRoleid: ROLE } },
      { method: 'get', path: '/permission/catalogue', input: {} },
      { method: 'get', path: '/permission/globalrole/detail', input: { nRoleid: ROLE } },
      { method: 'get', path: '/permission/globalroles/coverage', input: {} },
      { method: 'post', path: '/permission/globalrole/save', input: SAVE },
    ];
    const call = (r: Route, input: Record<string, unknown> = r.input, signed = true) => {
      let req = request(app.getHttpServer())[r.method](r.path);
      if (signed) req = req.set('Cookie', `access_token=${token()}`);
      return r.method === 'get' ? req.query(input) : req.send(input);
    };
    const route = (path: string) => ROUTES.find((r) => r.path === path)!;
    const FAILED = { msg: -1, value: 'Failed' };

    describe.each(ROUTES.map((r) => [`${r.method.toUpperCase()} ${r.path}`, r] as const))('%s', (_label, r) => {
      it('refuses an unsigned call before any lookup', async () => {
        const res = await call(r, r.input, false);
        expect(res.status).toBe(403);
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(db.executeRef).not.toHaveBeenCalled();
      });

      it('refuses a signed-in non-admin with the super-admin check, not the case-admin one', async () => {
        const res = await call(r);
        expect(res.status).toBe(403);
        expect(res.body).toEqual({ message: 'Admin rights required' });
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(db.executeRef).not.toHaveBeenCalled();
      });

      it('refuses a case admin who names their own case', async () => {
        caseAdmin = true;
        const res = await call(r, { ...r.input, nCaseid: CASE });
        expect(res.status).toBe(403);
        expect(res.body).toEqual({ message: 'Admin rights required' });
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(db.executeRef).not.toHaveBeenCalled();
      });

      it('lets a super admin through as the signed-in user, never a forged nMasterid', async () => {
        superAdmin = true;
        const res = await call(r, { ...r.input, nMasterid: FORGED });
        expect([200, 201]).toContain(res.status);
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(db.executeRef).toHaveBeenCalledTimes(1);
        expect(db.executeRef.mock.calls[0][1]).toEqual(expect.objectContaining({ nMasterid: USER }));
      });

      it('answers a database failure with { msg -1, value Failed } and no database text', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: false, error: 'relation "GlobalRole" does not exist' });
        const res = await call(r);
        expect(res.body).toEqual(FAILED);
        expect(res.text).not.toContain('GlobalRole');
        expect(res.text).not.toContain('error');
      });

      it('answers a busy global roles key (a 55P03, thrown or as its message) as the normal "try again" answer, no database text', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: false, error: 'Roles are being updated, try again' });
        const res = await call(r);
        expect([200, 201]).toContain(res.status);
        expect(res.body).toEqual(BUSY);
        db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '55P03', message: 'could not obtain lock on row in relation "GlobalRole"' } });
        const thrown = await call(r);
        expect([200, 201]).toContain(thrown.status);
        expect(thrown.body).toEqual(BUSY);
        expect(thrown.text).not.toContain('GlobalRole');
      });

      it('refuses a key the route does not know with a 400 before the database', async () => {
        superAdmin = true;
        // A team id: no route here takes one (POST permission/userrole changes the role only, never the team).
        const res = await call(r, { ...r.input, nTeamid: COPY });
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });
    });

    it('documents the eleven routes in the OpenAPI document main.ts builds at start-up (jDenied as a list of numbers)', () => {
      const doc = SwaggerModule.createDocument(app, new DocumentBuilder().build());
      for (const r of ROUTES) {
        expect(doc.paths[r.path]?.[r.method]).toBeDefined();
      }
      const schemas = doc.components?.schemas as Record<string, any>;
      expect(schemas.globalRoleBuilderReq.properties.jDenied).toEqual(expect.objectContaining({ type: 'array', items: { type: 'number' } }));
      expect(schemas.globalRoleTemplateReq.properties.jDenied).toEqual(expect.objectContaining({ type: 'array', items: { type: 'number' } }));
      expect(schemas.globalRoleTemplateReq.required).toEqual(expect.arrayContaining(['nRoleid', 'jDenied']));
      const listParams = (doc.paths['/permission/userroles'].get.parameters ?? []).map((p: any) => p.name).sort();
      expect(listParams).toEqual(expect.arrayContaining(['cSearch', 'nCaseid', 'nRoleid', 'pageNumber', 'pageSize']));
      expect(schemas.globalUserRoleSetReq.required).toEqual(expect.arrayContaining(['nUserid', 'nCaseid', 'nRoleid']));
      expect(Object.keys(schemas.globalUserRoleSetReq.properties).sort()).toEqual(['nCaseid', 'nRoleid', 'nUserid']);
      // The checked apply: the preview's nVersion (text of digits) and counts go back with the role id.
      const applyRef = (doc.paths['/permission/globalrole/apply'].post.requestBody as any)?.content?.['application/json']?.schema?.$ref as string;
      const applySchema = schemas[applyRef.split('/').pop()!];
      expect(Object.keys(applySchema.properties).sort()).toEqual(['nCases', 'nPeople', 'nPeopleDisabled', 'nRoleid', 'nVersion']);
      expect(applySchema.required).toEqual(expect.arrayContaining(['nRoleid', 'nVersion', 'nCases', 'nPeople', 'nPeopleDisabled']));
      expect(applySchema.properties.nVersion).toEqual(expect.objectContaining({ type: 'string', pattern: '^[0-9]{1,19}$' }));
      expect(applySchema.properties.nCases).toEqual(expect.objectContaining({ type: 'integer', minimum: 0 }));
      const previewParams = (doc.paths['/permission/globalrole/apply-preview'].get.parameters ?? []).map((p: any) => p.name);
      expect(previewParams).toEqual(['nRoleid']);
    });

    describe('GET permission/globalroles', () => {
      it('returns the role list of et_global_rolelist', async () => {
        superAdmin = true;
        const rows = [{ nRoleid: ROLE, cRole: 'Case Admin', bDefault: true, bCustom: false, nBaseRoleid: null, nSrno: 1, jDenied: [5, 15], nCasesDiffer: 0, nHolders: 1, nHoldersDisabled: 0 }];
        db.executeRef.mockResolvedValueOnce({ success: true, data: [rows] });
        const res = await call(route('/permission/globalroles'), { nMasterid: FORGED });
        expect(res.status).toBe(200);
        expect(res.body).toEqual(rows);
        expect(db.executeRef).toHaveBeenCalledWith('global_rolelist', { nMasterid: USER });
      });

      it('maps the function refusal to { msg -1, value } (not a one-row list)', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
        const res = await call(route('/permission/globalroles'));
        expect(res.status).toBe(200);
        expect(res.body).toEqual({ msg: -1, value: 'Not allowed' });
      });
    });

    describe('POST permission/globalrole', () => {
      const r = () => route('/permission/globalrole');

      it('creates: trims the name and sends exactly the builder keys', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Created', nRoleid: ROLE, nUsers: 0 }]] });
        const res = await call(r(), { permission: 'N', cRole: '  Paralegal  ', nCopyRoleid: COPY, jDenied: [15, 5] });
        expect(res.status).toBe(201);
        expect(res.body).toEqual({ msg: 1, value: 'Created', nRoleid: ROLE, nUsers: 0 });
        expect(db.executeRef).toHaveBeenCalledWith('global_rolebuilder', { permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY, jDenied: [15, 5], nMasterid: USER });
      });

      it("creates with the copy source's template when jDenied is null or missing; [] denies nothing", async () => {
        superAdmin = true;
        expect((await call(r(), { permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY, jDenied: null })).status).toBe(201);
        expect((await call(r(), { permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY })).status).toBe(201);
        expect((await call(r(), { permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY, jDenied: [] })).status).toBe(201);
        expect(db.executeRef.mock.calls[2][1].jDenied).toEqual([]);
      });

      it('renames and removes; a refusal row comes back as it came', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Renamed', nRoleid: ROLE, nUsers: 4 }]] });
        expect((await call(r(), { permission: 'E', nRoleid: ROLE, cRole: 'Senior Paralegal' })).body).toEqual({ msg: 1, value: 'Renamed', nRoleid: ROLE, nUsers: 4 });
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Role has users', nRoleid: ROLE, nUsers: 4 }]] });
        const removed = await call(r(), { permission: 'D', nRoleid: ROLE });
        expect(removed.status).toBe(201);
        expect(removed.body).toEqual({ msg: -1, value: 'Role has users', nRoleid: ROLE, nUsers: 4 });
        expect(db.executeRef).toHaveBeenLastCalledWith('global_rolebuilder', { permission: 'D', nRoleid: ROLE, nMasterid: USER });
      });

      it('accepts a 50-character name and the module ids 1 and 16', async () => {
        superAdmin = true;
        expect((await call(r(), { ...r().input, cRole: 'x'.repeat(50) })).status).toBe(201);
        expect((await call(r(), { ...r().input, jDenied: [1, 16] })).status).toBe(201);
      });

      it.each([
        ["an action other than 'N', 'E' or 'D'", { permission: 'X' }],
        ['no action', { permission: undefined }],
        ['an empty name', { cRole: '' }],
        ['a name of spaces only', { cRole: '   ' }],
        ['a name longer than 50 characters', { cRole: 'x'.repeat(51) }],
        ['a name that is not text', { cRole: 5 }],
        ['a role id that is not a UUID', { nRoleid: '7' }],
        ['an empty role id', { nRoleid: '' }],
        ['a copy-source id that is not a UUID', { nCopyRoleid: "x'; DROP TABLE" }],
        ['jDenied as text', { jDenied: '[1,2]' }],
        ['jDenied as an object', { jDenied: { 1: true } }],
        ['a module id 0', { jDenied: [0] }],
        ['a module id 17', { jDenied: [17] }],
        ['a fractional module id', { jDenied: [1.5] }],
        ['a module id as text', { jDenied: ['3'] }],
        ['a repeated module id', { jDenied: [3, 3] }],
        ['a case id (the route has none)', { nCaseid: CASE }],
      ])('refuses %s with a 400 before the database', async (_label, change) => {
        superAdmin = true;
        const res = await call(r(), { ...r().input, ...change });
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });
    });

    describe('POST permission/globalrole/template', () => {
      const r = () => route('/permission/globalrole/template');

      it('sends nRoleid and jDenied ([] = deny nothing) and returns the row', async () => {
        superAdmin = true;
        const row = { msg: 1, value: 'Updated', nRoleid: ROLE, jDenied: [], nCasesDiffer: 2 };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
        const res = await call(r(), { nRoleid: ROLE, jDenied: [] });
        expect(res.status).toBe(201);
        expect(res.body).toEqual(row);
        expect(db.executeRef).toHaveBeenCalledWith('global_role_template', { nRoleid: ROLE, jDenied: [], nMasterid: USER });
      });

      it('returns a refusal row as it came', async () => {
        superAdmin = true;
        const refusal = { msg: -1, value: 'Role not found', nRoleid: null, jDenied: null, nCasesDiffer: null };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[refusal]] });
        expect((await call(r())).body).toEqual(refusal);
      });

      it.each([
        ['no role id', { nRoleid: undefined }],
        ['a role id that is not a UUID', { nRoleid: 'role-1' }],
        ['no jDenied', { jDenied: undefined }],
        ['a null jDenied', { jDenied: null }],
        ['a module id 0', { jDenied: [0] }],
        ['a module id 17', { jDenied: [17] }],
        ['a repeated module id', { jDenied: [2, 2] }],
        ['a module id as text', { jDenied: ['2'] }],
      ])('refuses %s with a 400 before the database', async (_label, change) => {
        superAdmin = true;
        const res = await call(r(), { ...r().input, ...change });
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });
    });

    describe('GET permission/globalrole/apply-preview and POST permission/globalrole/apply (checked against the preview)', () => {
      const PLAN = { nRoleid: ROLE, nCases: 3, nPeople: 7, nPeopleDisabled: 1, nSkipped: 2, jDenied: [5, 15] };
      const apply = () => route('/permission/globalrole/apply');
      const CHECKED = { nRoleid: ROLE, nVersion: '42', nCases: 3, nPeople: 7, nPeopleDisabled: 1 };

      it('preview reads the plan for nRoleid as the signed-in user: counts, nSkipped, nVersion as text (a bigint past 2^53 intact), jDenied', async () => {
        superAdmin = true;
        const row = { msg: 1, value: 'Preview', ...PLAN, nVersion: '9007199254740993' };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
        const res = await call(route('/permission/globalrole/apply-preview'), { nRoleid: ROLE, nMasterid: FORGED });
        expect(res.status).toBe(200);
        expect(res.body).toEqual(row);
        expect(res.text).toContain('"nVersion":"9007199254740993"');
        expect(db.executeRef).toHaveBeenCalledWith('global_role_apply_preview', { nRoleid: ROLE, nMasterid: USER });
      });

      it('a preview refusal comes back as it came, the other fields null', async () => {
        superAdmin = true;
        const refusal = { msg: -1, value: 'Role not found', nRoleid: ROLE, nCases: null, nPeople: null, nPeopleDisabled: null, nSkipped: null, nVersion: null, jDenied: null };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[refusal]] });
        expect((await call(route('/permission/globalrole/apply-preview'))).body).toEqual(refusal);
      });

      it('apply runs et_global_role_apply once with the preview values and the signed-in user; Applied comes back with nVersion as text', async () => {
        superAdmin = true;
        const row = { msg: 1, value: 'Applied', ...PLAN, nVersion: '43' };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
        const res = await call(apply(), { ...CHECKED, nMasterid: FORGED });
        expect(res.status).toBe(201);
        expect(res.body).toEqual(row);
        expect(db.executeRef).toHaveBeenCalledTimes(1);
        expect(db.executeRef).toHaveBeenCalledWith('global_role_apply', { ...CHECKED, nMasterid: USER });
      });

      it('apply takes nVersion as a whole number or digits and the counts as whole numbers or digits; it sends nVersion as digits, the counts as numbers', async () => {
        superAdmin = true;
        const res = await call(apply(), { nRoleid: ROLE, nVersion: 42, nCases: '3', nPeople: '7', nPeopleDisabled: '0' });
        expect(res.status).toBe(201);
        expect(db.executeRef).toHaveBeenLastCalledWith('global_role_apply', { nRoleid: ROLE, nVersion: '42', nCases: 3, nPeople: 7, nPeopleDisabled: 0, nMasterid: USER });
        expect((await call(apply(), { ...CHECKED, nVersion: '9223372036854775807' })).status).toBe(201);
        expect(db.executeRef.mock.calls[1][1].nVersion).toBe('9223372036854775807');
        expect((await call(apply(), { ...CHECKED, nVersion: '0', nCases: 0, nPeople: 0, nPeopleDisabled: 0 })).status).toBe(201);
        expect((await call(apply(), { ...CHECKED, nVersion: 0, nCases: 2147483647, nPeople: '2147483647', nPeopleDisabled: 2147483647 })).status).toBe(201);
        expect(db.executeRef.mock.calls[3][1]).toEqual({ nRoleid: ROLE, nVersion: '0', nCases: 2147483647, nPeople: 2147483647, nPeopleDisabled: 2147483647, nMasterid: USER });
      });

      it("apply: 'Changed since preview' is a normal answer with the fresh values, so the page can ask again", async () => {
        superAdmin = true;
        const changed = { msg: -1, value: 'Changed since preview', nRoleid: ROLE, nCases: 4, nPeople: 9, nPeopleDisabled: 0, nSkipped: 1, nVersion: '44', jDenied: [5] };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[changed]] });
        const res = await call(apply());
        expect(res.status).toBe(201);
        expect(res.body).toEqual(changed);
      });

      it('apply: the busy row and another refusal come back as they came', async () => {
        superAdmin = true;
        const busy = { ...BUSY, nRoleid: ROLE, nCases: null, nPeople: null, nPeopleDisabled: null, nSkipped: null, nVersion: null, jDenied: null };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[busy]] });
        const res = await call(apply());
        expect(res.status).toBe(201);
        expect(res.body).toEqual(busy);
        const refusal = { msg: -1, value: 'Role not found', nRoleid: ROLE, nCases: null, nPeople: null, nPeopleDisabled: null, nSkipped: null, nVersion: null, jDenied: null };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[refusal]] });
        expect((await call(apply())).body).toEqual(refusal);
      });

      it.each([
        ['GET', '/permission/globalrole/apply-preview', 'no role id', {}],
        ['GET', '/permission/globalrole/apply-preview', 'an empty role id', { nRoleid: '' }],
        ['GET', '/permission/globalrole/apply-preview', 'a role id that is not a UUID', { nRoleid: "1' OR '1'='1" }],
      ])('%s %s refuses %s with a 400 before the database', async (_m, path, _label, input) => {
        superAdmin = true;
        const res = await call(route(path), input as Record<string, unknown>);
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });

      it.each([
        ['no body', null],
        ['no role id', { nRoleid: undefined }],
        ['a role id that is not a UUID', { nRoleid: 7 }],
        ['a case id (the route has none)', { nCaseid: CASE }],
        ['no nVersion', { nVersion: undefined }],
        ['a null nVersion', { nVersion: null }],
        ['an empty nVersion', { nVersion: '' }],
        ['a negative nVersion', { nVersion: -1 }],
        ['a negative nVersion as text', { nVersion: '-1' }],
        ['a fractional nVersion', { nVersion: 1.5 }],
        ['a fractional nVersion as text', { nVersion: '1.5' }],
        ['an nVersion with a letter', { nVersion: '12a' }],
        ['an nVersion with a space', { nVersion: ' 12' }],
        ['an nVersion past the bigint range', { nVersion: '9223372036854775808' }],
        ['an nVersion of 20 digits', { nVersion: '00000000000000000001' }],
        ['an nVersion number past 2^53 (precision already lost; send the text)', { nVersion: 9007199254740993 }],
        ['an nVersion as true', { nVersion: true }],
        ['an nVersion as a list', { nVersion: ['42'] }],
        ['no nCases', { nCases: undefined }],
        ['no nPeople', { nPeople: undefined }],
        ['no nPeopleDisabled', { nPeopleDisabled: undefined }],
        ['a null nPeople', { nPeople: null }],
        ['a negative nCases', { nCases: -1 }],
        ['a negative nCases as text', { nCases: '-1' }],
        ['a fractional nPeople', { nPeople: 1.5 }],
        ['a fractional nPeople as text', { nPeople: '1.5' }],
        ['an nPeopleDisabled past the int range', { nPeopleDisabled: 2147483648 }],
        ['an nPeopleDisabled past the int range as text', { nPeopleDisabled: '2147483648' }],
        ['an empty nCases', { nCases: '' }],
        ['an nCases with a letter', { nCases: '3x' }],
        ['an nCases as true', { nCases: true }],
        ['an nPeople as a list', { nPeople: [7] }],
      ])('POST /permission/globalrole/apply refuses %s with a 400 before the database', async (_label, change) => {
        superAdmin = true;
        const res = await call(apply(), change === null ? {} : { ...CHECKED, ...change });
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });
    });

    describe('GET permission/userroles', () => {
      const r = () => route('/permission/userroles');
      const page = { msg: 1, value: 'Users', nTotal: 0, nPageNumber: 1, nPageSize: 50, jRows: [] };

      it('sends every filter, the page as numbers and the signed-in user; returns the envelope', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[page]] });
        const res = await call(r(), { cSearch: '  ada  ', nRoleid: ROLE, nCaseid: CASE, pageNumber: '2', pageSize: '20', nMasterid: FORGED });
        expect(res.status).toBe(200);
        expect(res.body).toEqual(page);
        expect(db.executeRef).toHaveBeenCalledWith('global_userroles',
          { cSearch: 'ada', nRoleid: ROLE, nCaseid: CASE, pageNumber: 2, pageSize: 20, nMasterid: USER });
      });

      it('treats empty filters as no filter and the page as the default (the URL ?cSearch=&nRoleid=&...)', async () => {
        superAdmin = true;
        const res = await call(r(), { cSearch: '', nRoleid: '', nCaseid: '', pageNumber: '', pageSize: '' });
        expect(res.status).toBe(200);
        const sent = db.executeRef.mock.calls[0][1];
        expect(sent).toEqual({ cSearch: '', nMasterid: USER });
        expect(sent.nRoleid).toBeUndefined();
        expect(sent.pageNumber).toBeUndefined();
        expect(sent.pageSize).toBeUndefined();
      });

      it('caps the page size at 100 (the function caps it too)', async () => {
        superAdmin = true;
        expect((await call(r(), { pageSize: '101' })).status).toBe(200);
        expect((await call(r(), { pageSize: '999999999' })).status).toBe(200);
        expect((await call(r(), { pageSize: '100' })).status).toBe(200);
        expect(db.executeRef.mock.calls.map((c) => c[1].pageSize)).toEqual([100, 100, 100]);
      });

      it('returns the refusal row as it came', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
        expect((await call(r())).body).toEqual({ msg: -1, value: 'Not allowed' });
      });

      it.each([
        ['a role id that is not a UUID', { nRoleid: 'x' }],
        ['a case id that is not a UUID', { nCaseid: "1'; DROP TABLE" }],
        ['page number 0', { pageNumber: '0' }],
        ['a negative page number', { pageNumber: '-1' }],
        ['a fractional page number', { pageNumber: '1.5' }],
        ['a page number that is not a number', { pageNumber: 'abc' }],
        ['a page number of 10 digits', { pageNumber: '1234567890' }],
        ['page size 0', { pageSize: '0' }],
        ['a page size that is not a number', { pageSize: 'ten' }],
        ['a page size of 10 digits', { pageSize: '1234567890' }],
        ['a search longer than 100 characters', { cSearch: 'x'.repeat(101) }],
        ['a repeated search key (a list)', { cSearch: ['a', 'b'] }],
      ])('refuses %s with a 400 before the database', async (_label, change) => {
        superAdmin = true;
        const res = await call(r(), { ...r().input, ...change });
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });

      it('accepts a 100-character search and passes % and _ as they are (the function matches them literally)', async () => {
        superAdmin = true;
        expect((await call(r(), { cSearch: 'x'.repeat(100) })).status).toBe(200);
        expect((await call(r(), { cSearch: '50%_off' })).status).toBe(200);
        expect(db.executeRef.mock.calls[1][1].cSearch).toBe('50%_off');
      });
    });

    describe('POST permission/userrole (one person, one case: the role only)', () => {
      const r = () => route('/permission/userrole');

      it('sends exactly nUserid, nCaseid, nRoleid and the signed-in user to et_global_userrole_set; returns its row', async () => {
        superAdmin = true;
        const row = { msg: 1, value: 'Updated', nUserid: TARGET, nCaseid: CASE, nRoleid: ROLE, nPreviousRoleid: COPY };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
        const res = await call(r(), { nUserid: TARGET, nCaseid: CASE, nRoleid: ROLE, nMasterid: FORGED });
        expect(res.status).toBe(201);
        expect(res.body).toEqual(row);
        // One call, to the narrow function only (never the userbuilder et_user_team_management) and no case-admin lookup.
        expect(db.executeRef).toHaveBeenCalledTimes(1);
        expect(db.executeRef).toHaveBeenCalledWith('global_userrole_set', { nUserid: TARGET, nCaseid: CASE, nRoleid: ROLE, nMasterid: USER });
        expect(db.rowQuery).not.toHaveBeenCalled();
      });

      it.each([
        ['Not allowed', { nUserid: null, nCaseid: null, nRoleid: null, nPreviousRoleid: null }],
        ['Invalid request', { nUserid: null, nCaseid: null, nRoleid: null, nPreviousRoleid: null }],
        ['User not in case', { nUserid: TARGET, nCaseid: CASE, nRoleid: ROLE, nPreviousRoleid: null }],
        ['Invalid role', { nUserid: TARGET, nCaseid: CASE, nRoleid: ROLE, nPreviousRoleid: COPY }],
        ['Same role', { nUserid: TARGET, nCaseid: CASE, nRoleid: ROLE, nPreviousRoleid: ROLE }],
      ])('returns the refusal %s as it came (msg -1, the reason, the ids)', async (value, ids) => {
        superAdmin = true;
        const refusal = { msg: -1, value, ...ids };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[refusal]] });
        const res = await call(r());
        expect(res.status).toBe(201);
        expect(res.body).toEqual(refusal);
      });

      // Migration E review E1: this change and the team setup (et_user_team_management) can deadlock on the same person
      // in the same case. PostgreSQL rolls the aborted side back; the page is told to try again. No automatic retry.
      it('answers a deadlock (40P01, as its message or the error object) with the normal "try again" answer, one call, no database text', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: false, error: 'deadlock detected' });
        const message = await call(r());
        expect(message.status).toBe(201);
        expect(message.body).toEqual(BUSY);
        expect(db.executeRef).toHaveBeenCalledTimes(1);
        db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '40P01', message: 'deadlock detected', detail: 'Process 1 waits for ShareLock on transaction 2; relation "TeamRelation"' } });
        const thrown = await call(r());
        expect(thrown.status).toBe(201);
        expect(thrown.body).toEqual(BUSY);
        expect(thrown.text).not.toContain('TeamRelation');
        expect(thrown.text).not.toContain('deadlock');
        expect(db.executeRef).toHaveBeenCalledTimes(2);
      });

      it.each([
        ['no user id', { nUserid: undefined }],
        ['no case id', { nCaseid: undefined }],
        ['no role id', { nRoleid: undefined }],
        ['an empty user id', { nUserid: '' }],
        ['an empty case id', { nCaseid: '' }],
        ['an empty role id', { nRoleid: '' }],
        ['a null role id', { nRoleid: null }],
        ['a user id that is not a UUID', { nUserid: "1' OR '1'='1" }],
        ['a case id as a number', { nCaseid: 7 }],
        ['a role id as a list', { nRoleid: [ROLE] }],
        ['a team id (the team never changes here)', { nTeamid: COPY }],
        ['a first name (no profile field changes here)', { cFname: 'Eve' }],
        ['an email (no profile field changes here)', { cEmail: 'eve@example.test' }],
        ['a userbuilder action', { permission: 'E' }],
      ])('refuses %s with a 400 before the database', async (_label, change) => {
        superAdmin = true;
        const res = await call(r(), { ...r().input, ...change });
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });
    });

    describe('role catalogue routes (GET catalogue, globalrole/detail, globalroles/coverage; POST globalrole/save)', () => {
      const SAVE_ROUTE = () => route('/permission/globalrole/save');

      it('GET catalogue sends the signed-in user only and returns the rows', async () => {
        superAdmin = true;
        const rows = [{ cKey: 'case.view_case', cHeading: 'Case', cGroup: 'Access', cLabel: 'View case', bSensitive: false, nOrder: 1, nPMid: 3 }];
        db.executeRef.mockResolvedValueOnce({ success: true, data: [rows] });
        const res = await call(route('/permission/catalogue'), { nMasterid: FORGED });
        expect(res.status).toBe(200);
        expect(res.body).toEqual(rows);
        expect(db.executeRef).toHaveBeenCalledWith('pm_catalogue', { nMasterid: USER });
      });

      it('GET globalrole/detail sends nRoleid and the signed-in user; no role id or a bad one is a 400', async () => {
        superAdmin = true;
        const row = { msg: 1, value: 'Detail', nRoleid: ROLE, cRole: 'Paralegal', jOn: [], cVersion: '0.0' };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
        const res = await call(route('/permission/globalrole/detail'), { nRoleid: ROLE, nMasterid: FORGED });
        expect(res.body).toEqual(row);
        expect(db.executeRef).toHaveBeenCalledWith('global_role_detail', { nRoleid: ROLE, nMasterid: USER });
        db.executeRef.mockClear();
        expect((await call(route('/permission/globalrole/detail'), {})).status).toBe(400);
        expect((await call(route('/permission/globalrole/detail'), { nRoleid: 'x' })).status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });

      it('GET globalroles/coverage sends the signed-in user only; a refusal row is { msg -1, value }', async () => {
        superAdmin = true;
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
        const res = await call(route('/permission/globalroles/coverage'), { nMasterid: FORGED });
        expect(res.body).toEqual({ msg: -1, value: 'Not allowed' });
        expect(db.executeRef).toHaveBeenCalledWith('global_role_coverage', { nMasterid: USER });
      });

      it('POST globalrole/save sends the eight keys, with the signed-in user, and returns the row', async () => {
        superAdmin = true;
        const row = { msg: 1, value: 'Saved', nRoleid: ROLE, cVersion: '4.3' };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
        const res = await call(SAVE_ROUTE(), { ...SAVE, cRole: '  Paralegal  ', cPurpose: ' Prepares bundles ', nMasterid: FORGED });
        expect(res.status).toBe(201);
        expect(res.body).toEqual(row);
        expect(db.executeRef).toHaveBeenCalledWith('global_role_save', { ...SAVE, nMasterid: USER });
      });

      it('POST globalrole/save accepts nBasedOnRoleid null (Blank) and sends null', async () => {
        superAdmin = true;
        const res = await call(SAVE_ROUTE(), { jOn: [], cRole: 'Blank role', cAppliesTo: 'teams', nBasedOnRoleid: null });
        expect(res.status).toBe(201);
        expect(db.executeRef.mock.calls[0][0]).toBe('global_role_save');
        expect(db.executeRef.mock.calls[0][1].nBasedOnRoleid).toBeNull();
      });

      it('POST globalrole/save accepts an edit with no nBasedOnRoleid and an empty jOn', async () => {
        superAdmin = true;
        const res = await call(SAVE_ROUTE(), { nRoleid: ROLE, jOn: [], cVersion: '0.0' });
        expect(res.status).toBe(201);
        // Keys without a value are not sent at all (QueryBuilder would make a present c key '').
        expect(db.executeRef.mock.calls[0][1]).toStrictEqual({ nRoleid: ROLE, jOn: [], cVersion: '0.0', nMasterid: USER });
      });

      it.each([
        ['sessions'], ['case'], ['party'], ['teams'],
      ])('POST globalrole/save accepts cAppliesTo %s', async (cAppliesTo) => {
        superAdmin = true;
        expect((await call(SAVE_ROUTE(), { ...SAVE, cAppliesTo })).status).toBe(201);
      });

      it.each([
        ['an unknown body key', { nTeamid: COPY }],
        ['an unknown body key named like the database one', { cPassword: 'x' }],
        ['a jOn entry that is SQL', { jOn: ['DROP TABLE'] }],
        ['a jOn entry with a capital', { jOn: ['Case.view'] }],
        ['a jOn entry without a prefix', { jOn: ['view_case'] }],
        ['a jOn entry of 45 characters after the dot', { jOn: ['case.' + 'a'.repeat(45)] }],
        ['a jOn entry that is not text', { jOn: [5] }],
        ['jOn as text', { jOn: 'case.view_case' }],
        ['no jOn', { jOn: undefined }],
        ['a null jOn', { jOn: null }],
        ['186 jOn entries', { jOn: Array.from({ length: 186 }, (_v, i) => `case.k${i}`) }],
        ['a duplicate jOn entry', { jOn: ['case.view_case', 'case.view_case'] }],
        ['cAppliesTo all', { cAppliesTo: 'all' }],
        ['cPurpose of 201 characters', { cPurpose: 'p'.repeat(201) }],
        ['cPurpose of 201 characters after 5 spaces of padding', { cPurpose: ' '.repeat(5) + 'p'.repeat(201) }],
        ['an empty cRole', { cRole: '   ' }],
        ['cRole of 51 characters', { cRole: 'r'.repeat(51) }],
        ['cVersion abc', { cVersion: 'abc' }],
        ['cVersion 4', { cVersion: '4' }],
        ['cVersion 4.2.1', { cVersion: '4.2.1' }],
        ['an nRoleid that is not a UUID', { nRoleid: 'role-1' }],
        ['an nBasedOnRoleid that is not a UUID', { nBasedOnRoleid: 'role-1' }],
      ])('POST globalrole/save refuses %s with a 400 before the database', async (_label, change) => {
        superAdmin = true;
        const res = await call(SAVE_ROUTE(), { ...SAVE, ...change });
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });

      it('POST globalrole/save accepts 185 distinct jOn entries', async () => {
        superAdmin = true;
        const jOn = Array.from({ length: 185 }, (_v, i) => `case.k${i}`);
        expect((await call(SAVE_ROUTE(), { ...SAVE, jOn })).status).toBe(201);
      });

      it('GET catalogue and coverage refuse a key they do not know with a 400', async () => {
        superAdmin = true;
        expect((await call(route('/permission/catalogue'), { nRoleid: ROLE })).status).toBe(400);
        expect((await call(route('/permission/globalroles/coverage'), { nRoleid: ROLE })).status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });
    });
  });
  describe('POST permission/useroverride (one permission of one person)', () => {
    const body = { nCaseid: CASE, nUserid: TARGET, nPMid: 3, cState: 'deny' };
    const post = (b: object) => request(app.getHttpServer()).post('/permission/useroverride')
      .set('Cookie', `access_token=${token()}`).send(b);

    it('refuses an unsigned call and a member who is not case admin, before any write', async () => {
      expect((await request(app.getHttpServer()).post('/permission/useroverride').send(body)).status).toBe(403);
      const res = await post({ ...body, nMasterid: FORGED });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'Case Admin rights required' });
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('lets a case admin set it; the actor is the signed-in user, never a forged one', async () => {
      caseAdmin = true;
      const answer = { msg: 1, value: 'Updated', nUserid: TARGET, nPMid: 3, cOverride: 'deny', bValue: false };
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[answer]] });
      const res = await post({ ...body, nMasterid: FORGED });
      expect(res.status).toBe(201);
      expect(res.body).toEqual(answer);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('pm_user_override_set', { ...body, nMasterid: USER });
    });

    it('refuses the signed-in person as their own target, a super admin too, even with a forged actor', async () => {
      for (const asSuper of [false, true]) {
        caseAdmin = !asSuper; superAdmin = asSuper;
        const res = await post({ ...body, nUserid: USER, nMasterid: FORGED });
        expect(res.status).toBe(403);
        // A case admin is refused by the Roles and access card's person rule (2026-12-11) before the service's own check.
        expect(res.body).toEqual(asSuper
          ? { msg: -1, value: 'You cannot change your own permissions' }
          : { message: 'You cannot change your own permissions. A super admin can.', cCode: 'person_locked', cLock: 'self' });
      }
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it.each([
      ['a state other than role, allow or deny', { cState: 'grant' }],
      ['no state', { cState: undefined }],
      ['a permission number below 1', { nPMid: 0 }],
      ['a permission number above 16', { nPMid: 17 }],
      ['a permission number that is not whole', { nPMid: 2.5 }],
      ['a permission number sent as text', { nPMid: "1; select 1" }],
      ['a person id that is not a UUID', { nUserid: 'x' }],
      ['no person id', { nUserid: undefined }],
      ['a case id that is not a UUID', { nCaseid: 'case-1' }],
      ['a field the route does not know', { bValue: true }],
    ])('refuses %s with a 400 before the database (as a super admin)', async (_label, change) => {
      superAdmin = true;
      const res = await post({ ...body, ...change });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });
  });
  // The two older routes, when they name a person: the request object must reach the service (super admin or not),
  // and the signed-in person is never their own target.
  describe.each([
    ['updatemodule', { nCaseid: CASE, nUserid: TARGET, nPMid: 3, bValue: false }, 'pm_update_modules'],
    ['resetpermission', { nCaseid: CASE, nUserid: TARGET }, 'pm_reset_permission'],
  ] as const)('POST permission/%s for one person', (route, body, fn) => {
    const post = (b: object) => request(app.getHttpServer()).post(`/permission/${route}`)
      .set('Cookie', `access_token=${token()}`).send(b);
    const asTarget = (row: object | null, admins: string[] = []) => db.rowQuery.mockImplementation((async (sql: string, params: unknown[]) => {
      if (/"bMember"/.test(sql)) return { success: true, data: row ? [row] : [] };
      if (/"nRoleid" = \$2/.test(sql)) return { success: true, data: admins.map((nUserid) => ({ nUserid })) };
      return rowAnswer(sql, params);
    }) as never);
    afterEach(() => db.rowQuery.mockImplementation(rowAnswer as never));

    it('refuses the signed-in person as their own target, a super admin too', async () => {
      for (const asSuper of [false, true]) {
        caseAdmin = !asSuper; superAdmin = asSuper;
        const res = await post({ ...body, nUserid: USER, nMasterid: FORGED });
        expect(res.status).toBe(403);
        // A case admin is refused first by the Roles and access card (2026-12-11): updatemodule is a super admin's
        // alone, and resetpermission checks the person rule before the service's own check.
        const caseAdminRefusal = route === 'updatemodule'
          ? { message: 'Admin rights required' }
          : { message: 'You cannot change your own permissions. A super admin can.', cCode: 'person_locked', cLock: 'self' };
        expect(res.body).toEqual(asSuper ? { msg: -1, value: 'You cannot change your own permissions' } : caseAdminRefusal);
      }
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('a case admin may not change a Case Admin; a super admin may', async () => {
      asTarget({ bAdmin: false, bMember: true }, [TARGET]);
      caseAdmin = true;
      expect((await post(body)).status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();

      caseAdmin = false; superAdmin = true;
      expect((await post(body)).status).toBe(201);
      expect(db.executeRef).toHaveBeenCalledWith(fn, { ...body, nMasterid: USER });
    });

    it('refuses a super admin target and a person who is not in the case, also from a super admin', async () => {
      superAdmin = true;
      asTarget({ bAdmin: true, bMember: true });
      expect((await post(body)).body).toEqual({ msg: -1, value: 'Not allowed' });
      asTarget({ bAdmin: false, bMember: false });
      expect((await post(body)).body).toEqual({ msg: -1, value: 'User not in case' });
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a person id sent as a list', async () => {
      superAdmin = true;
      expect((await post({ ...body, nUserid: [TARGET] })).status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });
  });
});
