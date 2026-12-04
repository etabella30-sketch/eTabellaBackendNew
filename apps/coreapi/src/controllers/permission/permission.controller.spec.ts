import { INestApplication, Module, ValidationPipe } from '@nestjs/common';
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

const SECRET = 'permission-wiring-test-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const FORGED = '22222222-2222-4222-8222-222222222222';
const CASE = '33333333-3333-4333-8333-333333333333';
const ROLE = '44444444-4444-4444-8444-444444444444';
const COPY = '55555555-5555-4555-8555-555555555555';
const TARGET = '66666666-6666-4666-8666-666666666666';

@Module({ imports: [ConfigModule.forRoot({ isGlobal: true, ignoreEnvFile: true }), PermissionModule] })
class ProductionPermissionHarness {}

describe('production PermissionModule access control', () => {
  let app: INestApplication;
  let caseAdmin = false;
  // Redis session flag `a` = super admin (UserMaster.isAdmin), read by JwtMiddleware into req.isAdmin.
  let superAdmin = false;
  const db = {
    rowQuery: jest.fn(async () => ({ success: true, data: caseAdmin ? [{ '?column?': 1 }] : [] })),
    executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1 }]] } as any)),
  };

  beforeAll(async () => {
    const testing = await Test.createTestingModule({ imports: [ProductionPermissionHarness] })
      .overrideProvider(DbService).useValue(db)
      .overrideProvider(RedisDbService).useValue({ getValue: jest.fn(async () => JSON.stringify({ id: 'browser-1', a: superAdmin })) })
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
  beforeEach(() => { caseAdmin = false; superAdmin = false; db.rowQuery.mockClear(); db.executeRef.mockClear(); });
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
    const res = await request(app.getHttpServer()).post('/permission/resetpermission')
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, nMasterid: FORGED });
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ msg: 1 });
    expect(db.executeRef).toHaveBeenCalledWith('pm_reset_permission', expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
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
    const res = await request(app.getHttpServer()).get('/permission/permissionlist')
      .query({ nCaseid: CASE, nMasterid: FORGED }).set('Cookie', `access_token=${token()}`);
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ msg: 1, jPermission: ['RT'], jEnforced: ['RT', 'WS'] });
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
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
    const ROUTES: Route[] = [
      { method: 'get', path: '/permission/globalroles', input: {} },
      { method: 'post', path: '/permission/globalrole', input: { permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY, jDenied: [5, 15] } },
      { method: 'post', path: '/permission/globalrole/template', input: { nRoleid: ROLE, jDenied: [1, 16] } },
      { method: 'get', path: '/permission/globalrole/apply-preview', input: { nRoleid: ROLE } },
      { method: 'post', path: '/permission/globalrole/apply', input: { nRoleid: ROLE } },
      { method: 'get', path: '/permission/userroles', input: { cSearch: 'ada', pageNumber: '1', pageSize: '20' } },
      { method: 'post', path: '/permission/userrole', input: { nUserid: TARGET, nCaseid: CASE, nRoleid: ROLE } },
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

      it('refuses a key the route does not know with a 400 before the database', async () => {
        superAdmin = true;
        // A team id: no route here takes one (POST permission/userrole changes the role only, never the team).
        const res = await call(r, { ...r.input, nTeamid: COPY });
        expect(res.status).toBe(400);
        expect(db.executeRef).not.toHaveBeenCalled();
      });
    });

    it('documents the seven routes in the OpenAPI document main.ts builds at start-up (jDenied as a list of numbers)', () => {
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

    describe('GET permission/globalrole/apply-preview and POST permission/globalrole/apply', () => {
      it('preview reads the counts for nRoleid as the signed-in user', async () => {
        superAdmin = true;
        const row = { msg: 1, value: 'Preview', nRoleid: ROLE, nCases: 3, nPeople: 7, nPeopleDisabled: 1 };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
        const res = await call(route('/permission/globalrole/apply-preview'), { nRoleid: ROLE, nMasterid: FORGED });
        expect(res.status).toBe(200);
        expect(res.body).toEqual(row);
        expect(db.executeRef).toHaveBeenCalledWith('global_role_apply_preview', { nRoleid: ROLE, nMasterid: USER });
      });

      it('apply runs et_global_role_apply once and returns its counts; a refusal comes back as it came', async () => {
        superAdmin = true;
        const row = { msg: 1, value: 'Applied', nRoleid: ROLE, nCases: 3, nPeople: 7, nPeopleDisabled: 1 };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[row]] });
        const res = await call(route('/permission/globalrole/apply'), { nRoleid: ROLE, nMasterid: FORGED });
        expect(res.status).toBe(201);
        expect(res.body).toEqual(row);
        expect(db.executeRef).toHaveBeenCalledTimes(1);
        expect(db.executeRef).toHaveBeenCalledWith('global_role_apply', { nRoleid: ROLE, nMasterid: USER });
        const refusal = { msg: -1, value: 'Role not found', nRoleid: null, nCases: null, nPeople: null, nPeopleDisabled: null };
        db.executeRef.mockResolvedValueOnce({ success: true, data: [[refusal]] });
        expect((await call(route('/permission/globalrole/apply'))).body).toEqual(refusal);
      });

      it.each([
        ['GET', '/permission/globalrole/apply-preview', 'no role id', {}],
        ['GET', '/permission/globalrole/apply-preview', 'an empty role id', { nRoleid: '' }],
        ['GET', '/permission/globalrole/apply-preview', 'a role id that is not a UUID', { nRoleid: "1' OR '1'='1" }],
        ['POST', '/permission/globalrole/apply', 'no role id', {}],
        ['POST', '/permission/globalrole/apply', 'a role id that is not a UUID', { nRoleid: 7 }],
        ['POST', '/permission/globalrole/apply', 'a case id (the route has none)', { nRoleid: ROLE, nCaseid: CASE }],
      ])('%s %s refuses %s with a 400 before the database', async (_m, path, _label, input) => {
        superAdmin = true;
        const res = await call(route(path), input as Record<string, unknown>);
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
  });
});
