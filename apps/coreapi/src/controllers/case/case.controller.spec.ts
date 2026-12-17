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
import { CaseModule } from '../../modules/case/case.module';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { CASE_ACCESS_ASSIGNED_ONLY } from '@app/global/case-access/case-access.interceptor';
import { CaseController } from './case.controller';
import { HttpErrorFilter } from '@app/global/middleware/exception';

const SECRET = 'case-module-test-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const FORGED = '22222222-2222-4222-8222-222222222222';
const CASE = '33333333-3333-4333-8333-333333333333';

@Module({ imports: [ConfigModule.forRoot({ isGlobal: true, ignoreEnvFile: true }), CaseModule] })
class CaseHarness {}

describe('production CaseModule deletion access control', () => {
  let app: INestApplication;
  let caseAdmin = false;
  /** The session's admin flag (UserMaster.isAdmin through the account cache). */
  let admin = false;
  /** Keys on for the caller in the case, as et_my_case_allows answers (2026-12-11a). */
  let keysOn: string[] = [];
  /** The database's answers: the key checks (et_my_case_allows, et_my_case_catalogue) and the case admin row. */
  const answer = async (sql: string, params?: unknown[]): Promise<any> => (
    sql.includes('et_my_case_allows') || sql.includes('et_my_case_catalogue')
      ? { success: true, data: [{ ok: keysOn.includes(String(params?.[2])) }] }
      : { success: true, data: caseAdmin ? [{ '?column?': 1 }] : [] });
  const db = {
    rowQuery: jest.fn(answer),
    executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1 }]] } as any)),
  };
  const files = { createDirectoryHierarchy: jest.fn(async (_dir: string) => undefined) };

  beforeAll(async () => {
    const testing = await Test.createTestingModule({ imports: [CaseHarness] })
      .overrideProvider(DbService).useValue(db)
      .overrideProvider(FilesystemService).useValue(files)
      .overrideProvider(RedisDbService).useValue({ getValue: jest.fn(withActiveAccountCache(async () => JSON.stringify({ id: 'browser-1', a: admin }))) })
      .overrideProvider(ConfigService).useValue({ get: (key: string) => key === 'JWT_SECRET' ? SECRET : undefined })
      .overrideProvider(getRedisConnectionToken()).useValue({})
      .overrideProvider('KAFKA_SERVICE').useValue({ connect: jest.fn(), close: jest.fn(), emit: jest.fn(), send: jest.fn() })
      .compile();
    app = testing.createNestApplication({ logger: false });
    app.use(cookieParser());
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    // As main.ts: a refusal thrown by a handler reaches the client through the global filter's envelope.
    app.useGlobalFilters(new HttpErrorFilter());
    await app.init();
  });

  afterAll(async () => { await app?.close(); });
  beforeEach(() => { caseAdmin = false; admin = false; keysOn = []; jest.clearAllMocks(); });
  const token = () => jwt.sign({ userId: USER, broweserId: 'browser-1' }, SECRET);

  it('rejects an unsigned deletion before database access', async () => {
    const res = await request(app.getHttpServer()).post('/case/casedelete').send({ nCaseid: CASE });
    expect(res.status).toBe(403);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  // Delete case is the super admin's (Case card plan C2, 2026-12-11): everyone else is refused before the database,
  // case admins included (it was CaseAdminMiddleware, and the procedure refused a case admin with a 200 { msg: -1 }).
  const DENIED_ADMIN = { message: 'Admin rights required', cCode: 'permission_denied' };
  const remove = () => request(app.getHttpServer()).post('/case/casedelete')
    .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, nMasterid: FORGED });

  it('denies deletion to a member, before the database', async () => {
    const res = await remove();
    expect(res.status).toBe(403);
    expect(res.body).toEqual(DENIED_ADMIN);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('denies deletion to a case admin of the case, whatever their keys, before the database', async () => {
    caseAdmin = true;
    keysOn = ['case.view_case', 'case.edit_case_details', 'case.delete_case'];
    const res = await remove();
    expect(res.status).toBe(403);
    expect(res.body).toEqual(DENIED_ADMIN);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('allows a super admin and passes the signed-in actor to the delete operation', async () => {
    admin = true;
    const res = await remove();
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ msg: 1 });
    expect(db.executeRef).toHaveBeenCalledWith('admin_case_delete', expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
  });

  describe('POST case/casebuilder (new case): created, refused, or "try again" (migration D)', () => {
    const create = { cCasename: 'Alpha v Beta', cCaseno: 'C1', cDesc: 'Arbitration', permission: 'N' };
    const BUSY = { msg: -1, value: 'Roles are being updated, try again' };
    const post = () => request(app.getHttpServer()).post('/case/casebuilder').set('Cookie', `access_token=${token()}`).send(create);
    // Creating a case is the super admin's (2026-12-11, D6); the case card's own describe below covers everyone else.
    beforeEach(() => { admin = true; });

    it('a created case gets its folder and its Unassigned issue', async () => {
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Case Created', nCaseid: CASE }]] });
      const res = await post();
      expect(res.status).toBe(201);
      expect(res.body).toEqual({ msg: 1, value: 'Case Created', nCaseid: CASE });
      expect(db.executeRef).toHaveBeenNthCalledWith(1, 'admin_insertupdate_case', expect.objectContaining({ permission: 'N', nMasterid: USER }));
      expect(files.createDirectoryHierarchy).toHaveBeenCalledWith('doc/case' + CASE);
      expect(db.executeRef).toHaveBeenNthCalledWith(2, 'realtime_ensure_unassigned_issue', { nCaseid: CASE });
    });

    it.each([
      ['the busy row', BUSY],
      ['the admin refusal', { msg: -1, value: 'Admin rights required' }],
    ])('passes %s on as a normal 201 answer, with no folder and no issue for a case that was not created', async (_label, row) => {
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ ...row }]] });
      const res = await post();
      expect(res.status).toBe(201);
      expect(res.body).toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(files.createDirectoryHierarchy).not.toHaveBeenCalled();
    });

    it("answers a 55P03 from the seed (its message, or the error object) as the busy answer, never database text", async () => {
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'Roles are being updated, try again' });
      const message = await post();
      expect(message.status).toBe(201);
      expect(message.body).toEqual(BUSY);
      db.executeRef.mockResolvedValueOnce({ success: false, error: { code: '55P03', message: 'Roles are being updated, try again', where: 'PL/pgSQL function et_case_seed_default_roles(uuid)' } });
      const thrown = await post();
      expect(thrown.status).toBe(201);
      expect(thrown.body).toEqual(BUSY);
      expect(thrown.text).not.toContain('et_case_seed_default_roles');
      expect(files.createDirectoryHierarchy).not.toHaveBeenCalled();
    });

    it('keeps its other failures as they were (not mapped to busy)', async () => {
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'down' });
      expect((await post()).body).toEqual({ msg: -1, value: 'Creation failed', error: 'down' });
    });
  });

  describe('the Case card (2026-12-11, D6/D7): create is the super admin\'s, edit needs Edit case details, view needs View case', () => {
    const EDIT = { nCaseid: CASE, cCasename: 'Alpha v Beta', cCaseno: 'C1', cDesc: 'Arbitration', permission: 'E' };
    const DENIED_EDIT = { message: 'You do not have permission to edit this case.', cCode: 'permission_denied', cKey: 'case.edit_case_details' };
    const DENIED_VIEW = { message: 'You do not have permission to view this case.', cCode: 'permission_denied', cKey: 'case.view_case' };
    const build = (body: object) => request(app.getHttpServer()).post('/case/casebuilder').set('Cookie', `access_token=${token()}`).send(body);
    const detail = () => request(app.getHttpServer()).get('/case/casedetail').query({ nCaseid: CASE }).set('Cookie', `access_token=${token()}`);
    const allowsAsked = () => db.rowQuery.mock.calls.filter(([sql]) => String(sql).includes('et_my_case_allows'));

    it('refuses a new case from anyone but a super admin, before the database', async () => {
      caseAdmin = true;
      keysOn = ['case.edit_case_details'];
      const res = await build({ ...EDIT, nCaseid: undefined, permission: 'N' });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'Admin rights required', cCode: 'permission_denied' });
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it.each([[undefined], ['D'], ['e']])('refuses permission %p from anyone but a super admin', async (permission) => {
      caseAdmin = true;
      keysOn = ['case.edit_case_details'];
      const res = await build({ ...EDIT, permission });
      expect(res.status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('lets a case admin with Edit case details and View case save the pop-up\'s fields, as the signed-in actor', async () => {
      caseAdmin = true;
      keysOn = ['case.edit_case_details', 'case.view_case'];
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Case Updated', nCaseid: CASE }]] });
      const res = await build({ ...EDIT, nMasterid: FORGED });
      expect(res.status).toBe(201);
      expect(res.body).toEqual({ msg: 1, value: 'Case Updated', nCaseid: CASE });
      expect(db.executeRef).toHaveBeenCalledWith('admin_insertupdate_case', expect.objectContaining({ permission: 'E', nCaseid: CASE, nMasterid: USER }));
      expect(allowsAsked().map(c => c[1])).toEqual([[CASE, USER, 'case.edit_case_details'], [CASE, USER, 'case.view_case']]);
      expect(files.createDirectoryHierarchy).not.toHaveBeenCalled();
    });

    // Owner 2026-12-11 (found by the isolated-stack e2e): editing needs View case too. A case the person cannot view
    // is not theirs to edit, whatever Edit case details says.
    it('refuses a case admin with Edit case details but without View case, before the database', async () => {
      caseAdmin = true;
      keysOn = ['case.edit_case_details'];
      const res = await build(EDIT);
      expect(res.status).toBe(403);
      expect(res.body).toEqual(DENIED_EDIT);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a case admin without Edit case details, with the key, before the database', async () => {
      caseAdmin = true;
      keysOn = ['case.view_case'];
      const res = await build(EDIT);
      expect(res.status).toBe(403);
      expect(res.body).toEqual(DENIED_EDIT);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a member who is not a case admin of the case, even with the key on', async () => {
      keysOn = ['case.edit_case_details'];
      const res = await build(EDIT);
      expect(res.status).toBe(403);
      expect(res.body).toEqual(DENIED_EDIT);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses an edit with no case id, before the database', async () => {
      caseAdmin = true;
      keysOn = ['case.edit_case_details'];
      const res = await build({ ...EDIT, nCaseid: undefined });
      expect(res.status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses when the database cannot answer (never lets through on an error)', async () => {
      caseAdmin = true;
      db.rowQuery.mockImplementation(async (sql: string) => (String(sql).includes('et_my_case_allows')
        ? { success: false, error: 'down' } as any : { success: true, data: [{ '?column?': 1 }] }));
      try {
        const res = await build(EDIT);
        expect(res.status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
      } finally {
        db.rowQuery.mockImplementation(answer);
      }
    });

    it('lets a super admin create and edit without asking for keys (D9)', async () => {
      admin = true;
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1 }]] });
      try {
        expect((await build(EDIT)).status).toBe(201);
        expect((await build({ ...EDIT, nCaseid: undefined, permission: 'N' })).status).toBe(201);
        expect(allowsAsked()).toEqual([]);
      } finally {
        db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1 }]] });
      }
    });

    it('casedetail: a case admin with View case reads the case', async () => {
      caseAdmin = true;
      keysOn = ['case.view_case'];
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ nCaseid: CASE, cCasename: 'Alpha v Beta' }]] });
      const res = await detail();
      expect(res.status).toBe(200);
      expect(res.body).toEqual(expect.objectContaining({ nCaseid: CASE, cCasename: 'Alpha v Beta' }));
      expect(allowsAsked()[0][1]).toEqual([CASE, USER, 'case.view_case']);
    });

    it('casedetail: a case admin without View case is refused, with the key (D7)', async () => {
      caseAdmin = true;
      keysOn = ['case.edit_case_details'];
      const res = await detail();
      expect(res.status).toBe(403);
      expect(res.body).toEqual(DENIED_VIEW);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('casedetail: someone who is not a case admin is refused', async () => {
      keysOn = ['case.view_case'];
      const res = await detail();
      expect(res.status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('casedetail: a super admin reads any case without asking for keys', async () => {
      admin = true;
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ nCaseid: CASE }]] });
      expect((await detail()).status).toBe(200);
      expect(allowsAsked()).toEqual([]);
    });
  });
  // Case card plan C1 (b), 2026-12-11: the case record (the main app's case home) needs View case on for the caller in
  // the case, read strictly from the catalogue (et_my_case_catalogue); a super admin always. Ended access and archived
  // cases stay the case-access check's business, as before.
  describe('GET case/caseinfo needs View case (Case card plan C1 b)', () => {
    // Thrown by the handler, so it reaches the client in the global filter's envelope (as every main-app refusal); the
    // front end reads cCode / cKey from detailedError (CasePermissionService).
    const VIEW_REFUSED_BODY = { message: 'You do not have permission to view this case.', cCode: 'permission_denied', cKey: 'case.view_case' };
    const VIEW_REFUSED = expect.objectContaining({
      statusCode: 403, message: VIEW_REFUSED_BODY.message, detailedError: JSON.stringify(VIEW_REFUSED_BODY),
    });
    const info = () => request(app.getHttpServer()).get(`/case/caseinfo?nCaseid=${CASE}`).set('Cookie', `access_token=${token()}`);
    const keyAsked = () => db.rowQuery.mock.calls.filter(c => String(c[0]).includes('et_my_case_catalogue'));

    beforeEach(() => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ nCaseid: CASE, cCasename: 'Alpha v Beta', cCaseno: 'C1', cDesc: 'Arbitration' }]] } as any);
    });
    afterEach(() => { db.executeRef.mockImplementation(async () => ({ success: true, data: [[{ msg: 1 }]] } as any)); });

    it('serves the case record to a member with View case on, asking for the signed-in user', async () => {
      keysOn = ['case.view_case'];
      const res = await info();
      expect(res.status).toBe(200);
      expect(res.body).toEqual(expect.objectContaining({ nCaseid: CASE, cCasename: 'Alpha v Beta', cDesc: 'Arbitration' }));
      expect(keyAsked().map(c => c[1])).toEqual([[CASE, USER, 'case.view_case']]);
    });

    it('refuses a member with View case off, before the case is read', async () => {
      const res = await info();
      expect(res.status).toBe(403);
      expect(res.body).toEqual(VIEW_REFUSED);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a case admin with View case off too', async () => {
      caseAdmin = true;
      keysOn = ['case.edit_case_details'];
      const res = await info();
      expect(res.status).toBe(403);
      expect(res.body).toEqual(VIEW_REFUSED);
    });

    it('serves a super admin without asking for keys', async () => {
      admin = true;
      const res = await info();
      expect(res.status).toBe(200);
      expect(keyAsked()).toEqual([]);
    });

    it('refuses when the database cannot answer the key', async () => {
      db.rowQuery.mockImplementationOnce(async () => ({ success: false, error: 'down' } as any));
      const res = await info();
      expect(res.status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('keeps the RT page header for a session assignee with no team row, without asking for keys', async () => {
      const service = { viewCaseOn: jest.fn(async () => false), getCaseDetail: jest.fn(async () => ({ msg: 1, nCaseid: CASE, cCasename: 'Alpha v Beta', cCaseno: 'C1', cDesc: 'secret' })) };
      const controller = new CaseController(service as any);
      const out = await controller.getCaseinfo({ nCaseid: CASE, nMasterid: USER } as any, { [CASE_ACCESS_ASSIGNED_ONLY]: true });
      expect(out).toEqual({ msg: 1, nCaseid: CASE, cCasename: 'Alpha v Beta', cCaseno: 'C1' });
      expect(service.viewCaseOn).not.toHaveBeenCalled();
    });
  });

});
