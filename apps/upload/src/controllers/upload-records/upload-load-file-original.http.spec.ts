/**
 * Original load file routes over HTTP (owner decision D1, 2026-12-18): POST upload/load-file-original (multipart, one
 * file), GET upload/load-file-original/list and GET upload/load-file-original/download, with the upload app's caller
 * middleware, a stand-in for JwtMiddleware (it sets req.isAdmin as the real one does) and the global validation. The
 * service is a stand-in (it has its own spec); multer and the 25 MB limit are real. Also: the larger JSON body of
 * upload/load-file does not reach these routes, and the upload app registers the controller, service and storage.
 */
import 'reflect-metadata';
import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import { createHash } from 'crypto';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { Readable } from 'stream';
import { UploadCallerMiddleware } from '../../auth/upload-caller.middleware';
import { ChunksUploadService } from '../../services/chunks-upload/chunks-upload.service';
import { UploadModule } from '../../upload.module';
import { LOAD_FILE_ORIGINAL_MAX_BYTES } from '../../services/upload-records/load-file-original';
import { LoadFileOriginalStorage } from '../../services/upload-records/load-file-original.storage';
import { UploadLoadFileOriginalService } from '../../services/upload-records/upload-load-file-original.service';
import { LOAD_FILE_PATH, loadFileBodyParser } from '../../utility/load-file-body';
import { UploadLoadFileOriginalController } from './upload-load-file-original.controller';

const SECRET = 'upload-load-file-original-http-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const UP = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const ORIG = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const CSV = Buffer.from('Path,Tab\r\nVol 1/a.pdf,1\r\n');

let downloadBody = Buffer.from('Path,Tab\r\n');
const original = {
  keep: jest.fn(async (..._args: any[]) => ({ msg: 1, nOriginalid: ORIG, bAlready: false })),
  list: jest.fn(async (..._args: any[]) => ({ msg: 1, originals: [] })),
  download: jest.fn(async (..._args: any[]) => ({
    stream: Readable.from([downloadBody]), length: downloadBody.length, cName: 'Pièces "1".csv', contentType: 'text/csv',
  })),
};

/** As JwtMiddleware: the token user into the body (POST) or the query (GET), and isAdmin from the database. */
function fakeJwt(req: any, _res: any, next: () => void) {
  if (req.method === 'POST') { req.body = req.body ?? {}; req.body.nMasterid = USER; }
  if (req.method === 'GET') req.query.nMasterid = USER;
  req.isAdmin = req.headers['x-test-admin'] === '1';
  next();
}

@Module({
  controllers: [UploadLoadFileOriginalController],
  providers: [
    { provide: ConfigService, useValue: { get: (key: string) => ({ JWT_SECRET: SECRET } as Record<string, string>)[key] } },
    { provide: UploadLoadFileOriginalService, useValue: original },
    { provide: ChunksUploadService, useValue: { assertChunkOwner: jest.fn() } },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(fakeJwt, UploadCallerMiddleware).forRoutes(UploadLoadFileOriginalController);
  }
}

describe('original load file routes over HTTP', () => {
  let app: INestApplication;
  const token = `Bearer ${jwt.sign({ userId: USER }, SECRET)}`;
  const send = (attach: (r: request.Test) => request.Test, headers: Record<string, string> = { Authorization: token }) =>
    attach(request(app.getHttpServer()).post('/upload/load-file-original').set(headers));
  const form = (r: request.Test, bytes: Buffer = CSV, name = 'Index.csv') =>
    r.field('nCaseid', CASE).field('nUPid', UP).field('fileName', name).attach('file', bytes, { filename: name, contentType: 'text/csv' });

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    app.use(LOAD_FILE_PATH, loadFileBodyParser()); // as main.ts, before the app's own parsers
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    await app.init();
  });
  afterAll(async () => { await app?.close(); });
  beforeEach(() => { jest.clearAllMocks(); downloadBody = Buffer.from('Path,Tab\r\n'); });

  describe('POST upload/load-file-original', () => {
    it('not signed in: 401, nothing read or kept', async () => {
      const res = await send((r) => form(r), {});
      expect(res.status).toBe(401);
      expect(original.keep).not.toHaveBeenCalled();
    });

    it('one file: 200; the service gets the bytes with their size and SHA-256 (from the stream), the fields, the token user', async () => {
      const res = await send((r) => form(r)).set('x-test-admin', '1');
      expect(res.status).toBe(200);
      expect(res.body).toEqual({ msg: 1, nOriginalid: ORIG, bAlready: false });
      const [file, body, caller] = original.keep.mock.calls[0];
      expect(file.buffer.equals(CSV)).toBe(true);
      expect(file.size).toBe(CSV.length);
      expect(file.sha256).toBe(createHash('sha256').update(CSV).digest('hex'));
      expect(file.path).toBeUndefined(); // never on disk
      expect(body).toMatchObject({ nCaseid: CASE, nUPid: UP, fileName: 'Index.csv' });
      expect(caller).toEqual({ userId: USER });
      expect(original.keep.mock.calls[0]).toHaveLength(3); // the starter's own upload: no admin rule here
    });

    it('the UTF-8 name from the form field reaches the service as written', async () => {
      const res = await send((r) => form(r, CSV, 'Pièces – index.csv'));
      expect(res.status).toBe(200);
      expect(original.keep.mock.calls[0][1].fileName).toBe('Pièces – index.csv');
    });

    it('more than 25 MB: 413, the service is not asked', async () => {
      const res = await send((r) => form(r, Buffer.alloc(LOAD_FILE_ORIGINAL_MAX_BYTES + 1, 0x41)));
      expect(res.status).toBe(413);
      expect(original.keep).not.toHaveBeenCalled();
    });

    it('exactly 25 MB is taken', async () => {
      const res = await send((r) => form(r, Buffer.alloc(LOAD_FILE_ORIGINAL_MAX_BYTES, 0x41)));
      expect(res.status).toBe(200);
      expect(original.keep.mock.calls[0][0].size).toBe(LOAD_FILE_ORIGINAL_MAX_BYTES);
    });

    it('two files: 400, the service is not asked', async () => {
      const res = await send((r) => form(r).attach('file', CSV, { filename: 'b.csv' }));
      expect(res.status).toBe(400);
      expect(original.keep).not.toHaveBeenCalled();
    });

    it('a file under another field name: 400', async () => {
      const res = await send((r) => r.field('nCaseid', CASE).field('nUPid', UP).attach('other', CSV, { filename: 'Index.csv' }));
      expect(res.status).toBe(400);
      expect(original.keep).not.toHaveBeenCalled();
    });

    it('too many form fields: 400', async () => {
      const res = await send((r) => form(r).field('a', '1').field('b', '2').field('c', '3'));
      expect(res.status).toBe(400);
      expect(original.keep).not.toHaveBeenCalled();
    });

    it('a JSON body (no file) reaches the service without a file (it answers 400 itself)', async () => {
      await request(app.getHttpServer()).post('/upload/load-file-original').set({ Authorization: token })
        .send({ nCaseid: CASE, nUPid: UP });
      expect(original.keep.mock.calls[0][0]).toBeUndefined();
    });
  });

  describe('GET upload/load-file-original/list', () => {
    const get = (query: Record<string, string>, headers: Record<string, string> = { Authorization: token }) =>
      request(app.getHttpServer()).get('/upload/load-file-original/list').query(query).set(headers);

    it('not signed in: 401', async () => {
      expect((await get({ nCaseid: CASE, nUPid: UP }, {})).status).toBe(401);
      expect(original.list).not.toHaveBeenCalled();
    });

    it('200 with the case, the batch, the token user and isAdmin', async () => {
      const res = await get({ nCaseid: CASE, nUPid: UP }).set('x-test-admin', '1');
      expect(res.status).toBe(200);
      expect(res.body).toEqual({ msg: 1, originals: [] });
      expect(original.list).toHaveBeenCalledWith(expect.objectContaining({ nCaseid: CASE, nUPid: UP }), { userId: USER }, true);
    });

    it.each([
      [{ nCaseid: 'x', nUPid: UP }], [{ nCaseid: CASE }], [{ nCaseid: CASE, nUPid: UP, cKey: 'cases/x' }],
    ])('%j: 400', async (query) => {
      expect((await get(query as any)).status).toBe(400);
      expect(original.list).not.toHaveBeenCalled();
    });
  });

  describe('GET upload/load-file-original/download', () => {
    const get = (query: Record<string, string>, headers: Record<string, string> = { Authorization: token }) =>
      request(app.getHttpServer()).get('/upload/load-file-original/download').query(query).set(headers)
        .buffer(true).parse((res, cb) => { const parts: Buffer[] = []; res.on('data', (c: Buffer) => parts.push(c)); res.on('end', () => cb(null, Buffer.concat(parts))); });

    it('not signed in: 401, nothing opened', async () => {
      expect((await get({ nCaseid: CASE, nUPid: UP }, {})).status).toBe(401);
      expect(original.download).not.toHaveBeenCalled();
    });

    it('streams the file as an attachment with its name, type, size, nosniff and no caching', async () => {
      const res = await get({ nCaseid: CASE, nUPid: UP, nOriginalid: ORIG });
      expect(res.status).toBe(200);
      expect(Buffer.from(res.body).equals(downloadBody)).toBe(true);
      expect(res.headers['content-type']).toMatch(/^text\/csv/);
      expect(res.headers['content-length']).toBe(String(downloadBody.length));
      expect(res.headers['content-disposition'])
        .toBe(`attachment; filename="Pi_ces _1_.csv"; filename*=UTF-8''Pi%C3%A8ces%20%221%22.csv`);
      expect(res.headers['x-content-type-options']).toBe('nosniff');
      expect(res.headers['cache-control']).toBe('private, no-store');
      expect(original.download).toHaveBeenCalledWith(expect.objectContaining({ nCaseid: CASE, nUPid: UP, nOriginalid: ORIG }), { userId: USER }, false);
    });

    it('never answers a bucket address', async () => {
      const res = await get({ nCaseid: CASE, nUPid: UP });
      expect(res.headers.location).toBeUndefined();
      expect(JSON.stringify(res.headers)).not.toMatch(/cases\/|digitaloceanspaces|amazonaws/);
    });

    it.each([[{ nCaseid: CASE, nUPid: UP, nOriginalid: 'x' }], [{ nUPid: UP }]])('%j: 400', async (query) => {
      expect((await get(query as any)).status).toBe(400);
      expect(original.download).not.toHaveBeenCalled();
    });
  });
});

describe('the upload app registers the original load file', () => {
  it('controller, service and storage are part of UploadModule', () => {
    expect(Reflect.getMetadata('controllers', UploadModule)).toContain(UploadLoadFileOriginalController);
    const providers = Reflect.getMetadata('providers', UploadModule) as unknown[];
    expect(providers).toContain(UploadLoadFileOriginalService);
    expect(providers).toContain(LoadFileOriginalStorage);
  });
});
