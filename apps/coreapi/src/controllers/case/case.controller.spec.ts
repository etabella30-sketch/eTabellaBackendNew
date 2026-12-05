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

const SECRET = 'case-module-test-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const FORGED = '22222222-2222-4222-8222-222222222222';
const CASE = '33333333-3333-4333-8333-333333333333';

@Module({ imports: [ConfigModule.forRoot({ isGlobal: true, ignoreEnvFile: true }), CaseModule] })
class CaseHarness {}

describe('production CaseModule deletion access control', () => {
  let app: INestApplication;
  let caseAdmin = false;
  const db = {
    rowQuery: jest.fn(async () => ({ success: true, data: caseAdmin ? [{ '?column?': 1 }] : [] })),
    executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1 }]] } as any)),
  };
  const files = { createDirectoryHierarchy: jest.fn(async (_dir: string) => undefined) };

  beforeAll(async () => {
    const testing = await Test.createTestingModule({ imports: [CaseHarness] })
      .overrideProvider(DbService).useValue(db)
      .overrideProvider(FilesystemService).useValue(files)
      .overrideProvider(RedisDbService).useValue({ getValue: jest.fn(withActiveAccountCache(async () => JSON.stringify({ id: 'browser-1', a: false }))) })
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
  beforeEach(() => { caseAdmin = false; jest.clearAllMocks(); });
  const token = () => jwt.sign({ userId: USER, broweserId: 'browser-1' }, SECRET);

  it('rejects an unsigned deletion before database access', async () => {
    const res = await request(app.getHttpServer()).post('/case/casedelete').send({ nCaseid: CASE });
    expect(res.status).toBe(403);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('denies deletion when the signed-in user is not a case admin', async () => {
    const res = await request(app.getHttpServer()).post('/case/casedelete')
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, nMasterid: FORGED });
    expect(res.status).toBe(403);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.any(String), expect.arrayContaining([CASE, USER]));
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('allows a case admin and passes the signed-in actor to the delete operation', async () => {
    caseAdmin = true;
    const res = await request(app.getHttpServer()).post('/case/casedelete')
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, nMasterid: FORGED });
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ msg: 1 });
    expect(db.executeRef).toHaveBeenCalledWith('admin_case_delete', expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
  });

  describe('POST case/casebuilder (new case): created, refused, or "try again" (migration D)', () => {
    const create = { cCasename: 'Alpha v Beta', cCaseno: 'C1', cDesc: 'Arbitration', permission: 'N' };
    const BUSY = { msg: -1, value: 'Roles are being updated, try again' };
    const post = () => request(app.getHttpServer()).post('/case/casebuilder').set('Cookie', `access_token=${token()}`).send(create);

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
});
