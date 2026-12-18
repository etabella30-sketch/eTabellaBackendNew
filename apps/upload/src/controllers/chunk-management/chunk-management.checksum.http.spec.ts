/**
 * Upload redesign Phase 1, G1 + D2, over HTTP: the page's contract for a part's checksum and the expiry of an upload.
 * A real Nest HTTP app with the upload app's own multer registration (parts written to disk under their temporary name),
 * its chunk controllers and UploadCallerMiddleware; the case / permission checks are stubbed (they have their own specs),
 * Redis is a Map. Each test runs in an empty temp working directory.
 *
 * Contract:
 *  - POST upload-chunk, multipart: identifier, chunkNumber, nUPid, checksum (optional; SHA-256 of the part as 64 lower-case
 *    hex characters), then the file. 201 {m:1,i} when kept; 422 "This part arrived damaged. Send it again." when the part
 *    does not match; 400 when the checksum is malformed. Nothing is kept on 422 / 400.
 *  - GET status answers expiresAt (ISO) when the server holds a folder for the upload.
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
import { getQueueToken } from '@nestjs/bull';
import { MulterModule } from '@nestjs/platform-express';
import { Test } from '@nestjs/testing';
import { createHash } from 'crypto';
import * as fs from 'fs';
import * as jwt from 'jsonwebtoken';
import * as os from 'os';
import * as path from 'path';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { LogService } from '@app/global/utility/log/log.service';

import { UploadModule } from '../../upload.module';
import { UploadService } from '../../upload.service';
import { ChunksUploadService } from '../../services/chunks-upload/chunks-upload.service';
import { UtilityService } from '../../services/utility/utility.service';
import { QueueManageService } from '../../services/queue-manage/queue-manage.service';
import { UploadCallerMiddleware } from '../../auth/upload-caller.middleware';
import { ChunkManagementController } from './chunk-management.controller';
import { RealtimeUploadController } from '../realtime-upload/realtime-upload.controller';

const SECRET = 'upload-checksum-http-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const UPID = 'aaaaaaaa-0000-4000-8000-000000000004';
const ID = 'Exhibit 7 (final).pdf_7b1c2d3e-4f5a-4b6c-8d7e-9f0a1b2c3d4e';
const DIR = path.join('assets', 'upload-chunks', ID);
const sha = (data: Buffer | string) => createHash('sha256').update(data).digest('hex');

const redisValues = new Map<string, string>();
const rds = {
  getValue: jest.fn(async (key: string) => redisValues.get(key) ?? null),
  setValue: jest.fn(async (key: string, value: string) => { redisValues.set(key, value); }),
  getMaxFromList: jest.fn(async () => NaN),
  pushAndTrimList: jest.fn(async () => undefined),
};
const queue = () => ({ on: jest.fn(), add: jest.fn(async () => ({ id: 1 })), clean: jest.fn(async () => []) });
const CONFIG: Record<string, string> = { JWT_SECRET: SECRET, ASSETS: './assets/' };
const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn(), report: jest.fn(), log: jest.fn() };
const multerImport = (Reflect.getMetadata('imports', UploadModule) as any[]).find((m) => m?.module === MulterModule);

@Module({
  imports: [multerImport],
  controllers: [ChunkManagementController, RealtimeUploadController],
  providers: [
    UploadService, ChunksUploadService,
    { provide: ConfigService, useValue: { get: (key: string) => CONFIG[key] } },
    { provide: RedisDbService, useValue: rds },
    { provide: DbService, useValue: {} },
    { provide: CaseAccessGateService, useValue: {} },
    { provide: LogService, useValue: logs },
    { provide: UtilityService, useValue: { emit: jest.fn() } },
    { provide: QueueManageService, useValue: {} },
    ...['file-merge', 'sequence-file-merge', 'fileocr-process', 'convert'].map((name) => ({ provide: getQueueToken(name), useValue: queue() })),
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(UploadCallerMiddleware).forRoutes(ChunkManagementController, RealtimeUploadController);
  }
}

const ROUTES = [['upload'], ['realtime-upload']] as const;

describe('part checksum and expiry over HTTP', () => {
  let app: INestApplication;
  let home: string;
  let work: string;
  const auth = { Authorization: `Bearer ${jwt.sign({ userId: USER }, SECRET)}` };
  const http = () => request(app.getHttpServer());
  const status = (route: string) => http().get(`/${route}/status`).set(auth)
    .query({ identifier: ID, nUPid: UPID, nCaseid: CASE, cPath: `doc/case${CASE}/file_1.PDF`, cTotal: '2' });
  /** The page's order: identifier, chunkNumber, nUPid, checksum, then the file. */
  const chunk = (route: string, n: number, bytes: Buffer, checksum?: string | string[]) => {
    const req = http().post(`/${route}/upload-chunk`).set(auth).field('identifier', ID).field('chunkNumber', String(n)).field('nUPid', UPID);
    for (const value of checksum === undefined ? [] : Array.isArray(checksum) ? checksum : [checksum]) req.field('checksum', value);
    return req.attach('file', bytes, 'blob');
  };
  const held = () => (fs.existsSync(DIR) ? fs.readdirSync(DIR).sort() : []);

  beforeAll(async () => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    home = process.cwd();
    const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    await app.init();
  });
  afterAll(async () => {
    await app?.close();
    jest.restoreAllMocks();
  });
  beforeEach(() => {
    redisValues.clear();
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-checksum-http-'));
    process.chdir(work);
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  it.each(ROUTES)('/%s: a part whose checksum matches is kept with its checksum (201)', async (route) => {
    expect((await status(route)).status).toBe(200);
    const bytes = Buffer.from('part zero bytes');
    const res = await chunk(route, 0, bytes, sha(bytes));
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ m: 1, i: '0' });
    expect(held()).toEqual(['0', '0.sha256']);
    expect(fs.readFileSync(path.join(DIR, '0.sha256'), 'utf8')).toBe(sha(bytes));
  });

  it.each(ROUTES)('/%s: a part that does not match its checksum: 422 "arrived damaged", nothing kept', async (route) => {
    await status(route);
    const res = await chunk(route, 0, Buffer.from('part zero bytes'), sha('other bytes'));
    expect(res.status).toBe(422);
    expect(res.body).toEqual(expect.objectContaining({ statusCode: 422, message: 'This part arrived damaged. Send it again.' }));
    expect(held()).toEqual([]);
  });

  it.each(ROUTES)('/%s: a malformed checksum: 400, nothing kept', async (route) => {
    await status(route);
    const bytes = Buffer.from('p');
    for (const bad of [sha(bytes).toUpperCase(), 'abc', [sha(bytes), sha(bytes)]]) {
      const res = await chunk(route, 1, bytes, bad);
      expect(res.status).toBe(400);
    }
    expect(held()).toEqual([]);
  });

  it.each(ROUTES)('/%s: no checksum (today\'s page): kept as before, no checksum file', async (route) => {
    await status(route);
    const res = await chunk(route, 0, Buffer.from('p0'));
    expect(res.status).toBe(201);
    expect(held()).toEqual(['0']);
  });

  it('status: no expiresAt for a new upload; expiresAt = newest part + 7 days once a part is held', async () => {
    expect((await status('upload')).body).toEqual({ max: 0, msg: 1, parts: [] });
    await chunk('upload', 0, Buffer.from('p0'), sha('p0'));
    const when = new Date('2026-12-15T08:00:00Z');
    fs.utimesSync(path.join(DIR, '0'), when, when);
    fs.utimesSync(path.join(DIR, '0.sha256'), when, when);
    const res = await status('upload');
    expect(res.body).toEqual({ max: 0, msg: 1, parts: [0], expiresAt: '2026-12-22T08:00:00.000Z' });
  });
});
