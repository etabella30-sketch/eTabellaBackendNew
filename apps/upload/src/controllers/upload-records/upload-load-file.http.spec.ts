/**
 * Load file routes over HTTP (upload redesign 2026-12-17, PLAN 7.6): POST upload/load-file and GET
 * upload/load-file/results with the upload app's caller middleware, a stand-in for JwtMiddleware (it writes the token
 * user into the body as nMasterid and sets req.isAdmin, as the real one does) and the global validation (whitelist,
 * forbidNonWhitelisted). The service is a stand-in (it has its own spec). Also: the larger body this one route takes
 * (and only it), and the upload app registers the route, the service and its after-saved listener.
 */
import 'reflect-metadata';
import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { UploadCallerMiddleware } from '../../auth/upload-caller.middleware';
import { ChunksUploadService } from '../../services/chunks-upload/chunks-upload.service';
import { UploadModule } from '../../upload.module';
import { UploadLoadFileService } from '../../services/upload-records/upload-load-file.service';
import { UploadRecordsWiring } from '../../services/upload-records/upload-records.wiring';
import { LOAD_FILE_BODY_LIMIT, LOAD_FILE_PATH, loadFileBodyParser } from '../../utility/load-file-body';
import { UploadLoadFileController } from './upload-load-file.controller';
import { UploadRecordsController } from './upload-records.controller';
import { UploadCancelService } from '../../services/upload-records/upload-cancel.service';

const SECRET = 'upload-load-file-http-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const SECTION = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const UP = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const UD = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

const loadFile = {
  register: jest.fn(async (..._args: any[]) => ({ msg: 1, cStatus: 'received' })),
  results: jest.fn(async (..._args: any[]) => ({ msg: 1, loadFile: null, rows: [] })),
};
const cancel = { cancelRemaining: jest.fn(async () => ({ msg: 1 })) };

/** As JwtMiddleware: the token user into the body (POST) or the query (GET), and isAdmin from the database. */
function fakeJwt(req: any, _res: any, next: () => void) {
  if (req.method === 'POST') { req.body = req.body ?? {}; req.body.nMasterid = USER; }
  if (req.method === 'GET') req.query.nMasterid = USER;
  req.isAdmin = req.headers['x-test-admin'] === '1';
  next();
}

@Module({
  controllers: [UploadLoadFileController, UploadRecordsController],
  providers: [
    { provide: ConfigService, useValue: { get: (key: string) => ({ JWT_SECRET: SECRET } as Record<string, string>)[key] } },
    { provide: UploadLoadFileService, useValue: loadFile },
    { provide: UploadCancelService, useValue: cancel },
    { provide: ChunksUploadService, useValue: { assertChunkOwner: jest.fn() } },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(fakeJwt, UploadCallerMiddleware).forRoutes(UploadLoadFileController, UploadRecordsController);
  }
}

function body(over: Record<string, unknown> = {}) {
  return {
    nCaseid: CASE, nUPid: UP, nSectionid: SECTION, fileName: 'index.xlsx', fileBytes: 10, fileSha256: 'ab'.repeat(32),
    sheetName: 'Sheet1', nRowsTotal: 1, rows: [{ rowNo: 2, relPath: 'a.pdf', nUDid: UD, values: { tab: '1' } }], ...over,
  };
}

describe('load file routes over HTTP', () => {
  let app: INestApplication;
  const auth = { Authorization: `Bearer ${jwt.sign({ userId: USER }, SECRET)}` };
  const post = (b: any, headers: Record<string, string> = auth) => request(app.getHttpServer()).post('/upload/load-file').set(headers).send(b);

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    app.use(LOAD_FILE_PATH, loadFileBodyParser()); // as main.ts, before the app's own parsers
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    await app.init();
  });
  afterAll(async () => { await app?.close(); });
  beforeEach(() => jest.clearAllMocks());

  it('not signed in: 401, the service is not asked', async () => {
    const res = await post(body(), {});
    expect(res.status).toBe(401);
    expect(loadFile.register).not.toHaveBeenCalled();
  });

  it('with the nMasterid the token middleware adds: 200, the caller from the token, isAdmin passed on', async () => {
    const res = await post(body(), { ...auth, 'x-test-admin': '1' });
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ msg: 1, cStatus: 'received' });
    const [sent, caller, isAdmin] = loadFile.register.mock.calls[0];
    expect(sent).toEqual(expect.objectContaining({ nCaseid: CASE, nUPid: UP, nRowsTotal: 1, rows: body().rows }));
    expect(caller).toEqual({ userId: USER });
    expect(isAdmin).toBe(true);
  });

  it('not an administrator: isAdmin false', async () => {
    await post(body());
    expect(loadFile.register.mock.calls[0][2]).toBe(false);
  });

  it('an unknown field: 400, the service is not asked', async () => {
    const res = await post(body({ cPath: 'doc/x' }));
    expect(res.status).toBe(400);
    expect(loadFile.register).not.toHaveBeenCalled();
  });

  it('a refusal of the service keeps its status (404 switch off, 403 words)', async () => {
    const { ForbiddenException, NotFoundException } = await import('@nestjs/common');
    loadFile.register.mockRejectedValueOnce(new NotFoundException());
    expect((await post(body())).status).toBe(404);
    loadFile.register.mockRejectedValueOnce(new ForbiddenException('Only a Case Admin of this case or a Super Admin can have the details of a load file written by the server.'));
    const res = await post(body());
    expect(res.status).toBe(403);
    expect(res.body.message).toMatch(/Case Admin/);
  });

  it(`this route takes a body larger than the app's 100 kB (up to ${LOAD_FILE_BODY_LIMIT})`, async () => {
    const rows = Array.from({ length: 3000 }, (_, i) => ({ rowNo: i + 2, relPath: `Folder ${i}/file ${i}.pdf`, nUDid: UD,
      values: { description: 'x'.repeat(150) } }));
    const res = await post(body({ rows, nRowsTotal: 3000 }));
    expect(res.status).toBe(200);
    expect(loadFile.register.mock.calls[0][0].rows).toHaveLength(3000);
  });

  it('other routes keep the app\'s own body limit and parser', async () => {
    const small = await request(app.getHttpServer()).post('/upload/cancel-remaining').set(auth).send({ nCaseid: CASE, nUPid: UP });
    expect(small.status).not.toBe(413);
    const big = await request(app.getHttpServer()).post('/upload/cancel-remaining').set(auth)
      .send({ nCaseid: CASE, nUPid: UP, cReason: 'x'.repeat(200 * 1024) });
    expect(big.status).toBe(413);
  });

  it('GET results: the query and the caller reach the service', async () => {
    const res = await request(app.getHttpServer()).get('/upload/load-file/results').query({ nCaseid: CASE, nUPid: UP, nPage: 2, nPageSize: 100 }).set(auth);
    expect(res.status).toBe(200);
    const [query, caller, isAdmin] = loadFile.results.mock.calls[0];
    expect(query).toEqual(expect.objectContaining({ nCaseid: CASE, nUPid: UP, nPage: 2, nPageSize: 100 }));
    expect(caller).toEqual({ userId: USER });
    expect(isAdmin).toBe(false);
  });

  it('the upload app registers the route and the service', () => {
    expect(Reflect.getMetadata('controllers', UploadModule)).toContain(UploadLoadFileController);
    expect(Reflect.getMetadata('providers', UploadModule)).toEqual(expect.arrayContaining([UploadLoadFileService]));
  });
});

describe('UploadRecordsWiring: the load file is applied after each saved document', () => {
  const make = (enabled: boolean) => {
    const listeners: ((saved: any) => Promise<unknown>)[] = [];
    const records = { enabled, onSaved: jest.fn((l: any) => listeners.push(l)) };
    const cleaner = { onExpired: jest.fn() };
    const lf = { applySaved: jest.fn(async () => undefined) };
    new UploadRecordsWiring(records as any, cleaner as any, lf as any).onModuleInit();
    return { records, lf, listeners };
  };

  it('on: one listener, which applies the load file of the saved document', async () => {
    const { lf, listeners } = make(true);
    expect(listeners).toHaveLength(1);
    await listeners[0]({ nUPid: UP, nBundledetailid: UD });
    expect(lf.applySaved).toHaveBeenCalledWith({ nUPid: UP, nBundledetailid: UD });
  });

  it('off: no listener', () => {
    const { records } = make(false);
    expect(records.onSaved).not.toHaveBeenCalled();
  });
});
