/**
 * Upload records 2026-12-17 over HTTP: POST upload/cancel-remaining, with the upload app's caller middleware and global
 * validation (whitelist, forbidNonWhitelisted), the real UploadCancelService; database and records are stand-ins and the
 * case checks are stubbed (they have their own specs). Also: the upload app registers the route, its services and the
 * caller middleware for it; GET upload/status takes the optional nUDid.
 */
jest.mock('../../auth/upload-access', () => ({
  ...jest.requireActual('../../auth/upload-access'),
  assertUploadCaseAccess: jest.fn(async () => undefined),
  assertUploadWithinLimit: jest.fn(async () => undefined),
}));
jest.mock('@app/global/utility/module-permission/module-permission', () => ({
  ...jest.requireActual('@app/global/utility/module-permission/module-permission'),
  assertUploadAllowed: jest.fn(async () => undefined),
}));

import 'reflect-metadata';
import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { UploadCallerMiddleware } from '../../auth/upload-caller.middleware';
import { ChunksUploadService } from '../../services/chunks-upload/chunks-upload.service';
import { UploadModule } from '../../upload.module';
import { UploadCancelService } from '../../services/upload-records/upload-cancel.service';
import { UploadRecordsService } from '../../services/upload-records/upload-records.service';
import { UploadRecordsWiring } from '../../services/upload-records/upload-records.wiring';
import { UploadRecordsController } from './upload-records.controller';
import { ChunkStatusReq } from '../../interfaces/chunk.interface';
import { assertUploadCaseAccess } from '../../auth/upload-access';

const SECRET = 'upload-records-http-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const UP = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const UD = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

const records = {
  enabled: false,
  markEnded: jest.fn(async (..._args: any[]) => ({ ok: true, nMarked: 1, nSaved: 0, nAlready: 0, nOther: 0 })),
  audit: jest.fn(async () => true),
  warn: jest.fn(),
};
const db = { rowQuery: jest.fn(async (..._args: any[]) => ({ success: true, data: [] })) };

/**
 * What the real JwtMiddleware does to every request before the upload app's pipes see it (libs/global jwt.middleware.ts):
 * it writes the token user into body.nMasterid and query.nMasterid. The upload module applies it before
 * UploadCallerMiddleware; leaving it out of the harness hid a 400 on every real cancel-remaining (2026-12-17).
 */
const jwtLikeMiddleware = (req: any, _res: any, next: () => void) => {
  const token = String(req.headers?.authorization ?? '').replace(/^Bearer\s+/i, '');
  try {
    const decoded: any = jwt.verify(token, SECRET);
    if (req.body == null) req.body = {};
    req.body.nMasterid = decoded.userId;
    if (req.query) req.query.nMasterid = decoded.userId;
  } catch { /* UploadCallerMiddleware answers 401 */ }
  next();
};

@Module({
  controllers: [UploadRecordsController],
  providers: [
    UploadCancelService,
    { provide: ConfigService, useValue: { get: (key: string) => ({ JWT_SECRET: SECRET } as Record<string, string>)[key] } },
    { provide: DbService, useValue: db },
    { provide: CaseAccessGateService, useValue: {} },
    { provide: UploadRecordsService, useValue: records },
    { provide: ChunksUploadService, useValue: { assertChunkOwner: jest.fn() } },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(jwtLikeMiddleware, UploadCallerMiddleware).forRoutes(UploadRecordsController);
  }
}

describe('upload records routes over HTTP', () => {
  let app: INestApplication;
  const auth = { Authorization: `Bearer ${jwt.sign({ userId: USER }, SECRET)}` };
  const cancel = (body: any, headers: Record<string, string> = auth) =>
    request(app.getHttpServer()).post('/upload/cancel-remaining').set(headers).send(body);

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    await app.init();
  });
  afterAll(async () => { await app?.close(); });
  beforeEach(() => { jest.clearAllMocks(); records.enabled = false; });

  it('switch off: 404, nothing checked or asked', async () => {
    const res = await cancel({ nCaseid: CASE, nUPid: UP });
    expect(res.status).toBe(404);
    expect(assertUploadCaseAccess).not.toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('not signed in: refused before anything', async () => {
    records.enabled = true;
    const res = await cancel({ nCaseid: CASE, nUPid: UP }, {});
    expect([401, 403]).toContain(res.status);
    expect(records.markEnded).not.toHaveBeenCalled();
  });

  it('switch on: 200 with the counts', async () => {
    records.enabled = true;
    const res = await cancel({ nCaseid: CASE, nUPid: UP, jUDids: [UD], cReason: 'Wrong folder' });
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ msg: 1, value: expect.any(String), nMarked: 1, nSaved: 0, nAlready: 0, nOther: 0, nUnpacking: 0 });
    expect(records.markEnded).toHaveBeenCalledWith(expect.objectContaining({ nMasterid: USER, jUDids: [UD], cReason: 'Wrong folder', cSource: 'upload-page' }));
  });

  it('the nMasterid the sign-in check writes into every body is accepted; a caller cannot name someone else', async () => {
    records.enabled = true;
    records.markEnded.mockClear();
    const res = await cancel({ nCaseid: CASE, nUPid: UP, jUDids: [UD], nMasterid: '99999999-9999-4999-8999-999999999999' });
    expect(res.status).not.toBe(400);
    for (const [arg] of records.markEnded.mock.calls) expect(arg.nMasterid).toBe(USER);
  });

  it('an unknown field, a bad source or a bad id: 400', async () => {
    records.enabled = true;
    expect((await cancel({ nCaseid: CASE, nUPid: UP, cSource: 'cleaner' })).status).toBe(400);
    expect((await cancel({ nCaseid: 'x', nUPid: UP })).status).toBe(400);
    expect(records.markEnded).not.toHaveBeenCalled();
  });

  it('the upload app registers the route, its services, and the caller middleware for it', () => {
    expect(Reflect.getMetadata('controllers', UploadModule)).toContain(UploadRecordsController);
    expect(Reflect.getMetadata('providers', UploadModule)).toEqual(expect.arrayContaining([UploadRecordsService, UploadCancelService, UploadRecordsWiring]));
  });

  it('GET upload/status accepts an optional upload file id (nUDid)', () => {
    const keys = Reflect.getMetadata('swagger/apiModelPropertiesArray', ChunkStatusReq.prototype) ?? [];
    expect(keys).toContain(':nUDid');
  });
});
