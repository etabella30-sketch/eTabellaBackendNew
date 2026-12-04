import { INestApplication, Module, ValidationPipe } from '@nestjs/common';
import { ConfigModule, ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import { getRedisConnectionToken } from '@nestjs-modules/ioredis';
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
});
