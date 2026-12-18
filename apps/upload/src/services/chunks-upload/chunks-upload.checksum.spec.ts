/**
 * Upload redesign Phase 1, G1 (per-part checksum) and D2 (7-day retention, expiry shown).
 *  - upload-chunk takes an optional `checksum` field: SHA-256 of the part, 64 lower-case hex characters.
 *    Matches: the part is kept and its checksum kept beside it (`<n>.sha256`). Differs: 422, nothing kept.
 *    Malformed: 400, nothing kept. Absent: accepted as before (today's page sends none).
 *  - The checksum kept beside a part always describes the part held: a part sent again without one drops the old one.
 *  - status answers `expiresAt`: newest part / checksum activity + the retention (7 days unless set otherwise);
 *    the folder's own time when it holds no part; left out when the server holds no folder for the upload.
 * Each test runs in its own empty temp working directory (the chunk root is relative to it, as in production).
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

import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { createHash } from 'crypto';
import { BadRequestException, ForbiddenException, UnprocessableEntityException } from '@nestjs/common';

import { ChunksUploadService } from './chunks-upload.service';

const USER = '11111111-1111-4111-8111-111111111111';
const OTHER = '99999999-9999-4999-8999-999999999999';
const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '33333333-3333-4333-8333-333333333333';
const ID = 'file_0a1b2c3d4e5f.PDF_5b0c6a9e-1d2f-4a3b-8c4d-5e6f7a8b9c0d';
const PATH = `doc/case${CASE}/file_0a1b2c3d4e5f.PDF`;
const DIR = `assets/upload-chunks/${ID}`;
const caller = { userId: USER } as any;
const sha = (data: string) => createHash('sha256').update(data).digest('hex');
const at = (iso: string) => new Date(iso);

function setup(owner: string = USER, env: Record<string, string> = {}) {
  const store = new Map<string, string>();
  store.set(`upload-owner/${ID}`, JSON.stringify({ u: owner, c: CASE, p: PATH }));
  const redis = {
    getValue: jest.fn(async (key: string) => store.get(key) ?? null),
    setValue: jest.fn(async (key: string, value: string) => { store.set(key, value); }),
    getMaxFromList: jest.fn(async () => -1),
    pushAndTrimList: jest.fn(async () => undefined),
  };
  const queue = () => ({ on: jest.fn(), add: jest.fn(async () => ({ id: 'j1' })) });
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const config = { get: (k: string) => ({ ASSETS: './assets/', ...env } as Record<string, string>)[k] };
  const service = new ChunksUploadService(
    { tempChunkPath: 'assets/upload-chunks', redisKey: 'chunk/' } as any, redis as any, logs as any,
    queue() as any, queue() as any, queue() as any, queue() as any,
    config as any, { emit: jest.fn() } as any, {} as any, {} as any, {} as any,
  );
  return { service, redis, logs };
}

/** What multer leaves: the part under a temporary name in the upload's folder. */
function arrived(n: number, data: string): { path: string } {
  fs.mkdirSync(DIR, { recursive: true });
  const p = path.join(DIR, `${n}.${Math.random().toString(16).slice(2, 10)}.part`);
  fs.writeFileSync(p, data);
  return { path: p };
}
const send = (service: ChunksUploadService, n: number, data: string, extra: Record<string, unknown> = {}, as: any = caller) =>
  service.saveChunk(arrived(n, data) as any, { identifier: ID, chunkNumber: String(n), nUPid: UP, ...extra }, as);
const held = () => (fs.existsSync(DIR) ? fs.readdirSync(DIR).sort() : []);

describe('per-part checksum (G1) and expiry (D2)', () => {
  let home: string;
  let work: string;
  beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    home = process.cwd();
  });
  afterAll(() => jest.restoreAllMocks());
  beforeEach(() => {
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-checksum-'));
    process.chdir(work);
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  describe('upload-chunk with a checksum', () => {
    it('that matches: the part is kept, and its checksum beside it', async () => {
      const { service } = setup();
      await expect(send(service, 0, 'part zero', { checksum: sha('part zero') })).resolves.toEqual({ m: 1, i: '0' });
      expect(held()).toEqual(['0', '0.sha256']);
      expect(fs.readFileSync(path.join(DIR, '0'), 'utf8')).toBe('part zero');
      expect(fs.readFileSync(path.join(DIR, '0.sha256'), 'utf8')).toBe(sha('part zero'));
    });

    it('that differs: 422 "arrived damaged", the arriving part removed, nothing kept', async () => {
      const { service, logs } = setup();
      const error = await send(service, 0, 'part zero', { checksum: sha('something else') }).catch((e) => e);
      expect(error).toBeInstanceOf(UnprocessableEntityException);
      expect(error.getStatus()).toBe(422);
      expect(error.getResponse()).toEqual(expect.objectContaining({ statusCode: 422, message: 'This part arrived damaged. Send it again.' }));
      expect(held()).toEqual([]);
      expect(logs.info).toHaveBeenCalledWith(expect.stringMatching(/chunk 0 arrived damaged/), `upload/${UP}/${ID}`);
    });

    it('that differs, for a part held already: the earlier copy and its checksum stay as they were', async () => {
      const { service } = setup();
      await send(service, 2, 'good', { checksum: sha('good') });
      await expect(send(service, 2, 'g00d', { checksum: sha('good') })).rejects.toBeInstanceOf(UnprocessableEntityException);
      expect(held()).toEqual(['2', '2.sha256']);
      expect(fs.readFileSync(path.join(DIR, '2'), 'utf8')).toBe('good');
      expect(fs.readFileSync(path.join(DIR, '2.sha256'), 'utf8')).toBe(sha('good'));
    });

    it.each([
      ['upper-case hex', sha('p').toUpperCase()],
      ['too short', sha('p').slice(2)],
      ['not hex', `${sha('p').slice(1)}z`],
      ['empty', ''],
      ['sent twice (an array)', [sha('p'), sha('p')]],
    ])('that is malformed (%s): 400, nothing kept', async (_what, checksum) => {
      const { service } = setup();
      await expect(send(service, 1, 'p', { checksum })).rejects.toBeInstanceOf(BadRequestException);
      expect(held()).toEqual([]);
    });

    it('a part with a checksum for someone else\'s upload is still refused (403, not hashed) and leaves nothing behind', async () => {
      const { service } = setup(OTHER);
      await expect(send(service, 1, 'p', { checksum: sha('p') })).rejects.toBeInstanceOf(ForbiddenException);
      expect(held()).toEqual([]);
    });

    it('a part sent again with a checksum replaces the part and its checksum', async () => {
      const { service } = setup();
      await send(service, 4, 'first', { checksum: sha('first') });
      await send(service, 4, 'again', { checksum: sha('again') });
      expect(held()).toEqual(['4', '4.sha256']);
      expect(fs.readFileSync(path.join(DIR, '4'), 'utf8')).toBe('again');
      expect(fs.readFileSync(path.join(DIR, '4.sha256'), 'utf8')).toBe(sha('again'));
    });
  });

  describe('upload-chunk without a checksum (today\'s page)', () => {
    it('is accepted as before, and no checksum is kept', async () => {
      const { service } = setup();
      await expect(send(service, 0, 'p0')).resolves.toEqual({ m: 1, i: '0' });
      expect(held()).toEqual(['0']);
    });

    it('drops the checksum of an earlier copy (what is kept always describes the part held)', async () => {
      const { service } = setup();
      await send(service, 3, 'old', { checksum: sha('old') });
      await send(service, 3, 'new');
      expect(held()).toEqual(['3']);
      expect(fs.readFileSync(path.join(DIR, '3'), 'utf8')).toBe('new');
    });
  });

  describe('status: expiresAt', () => {
    const touch = (name: string, iso: string) => {
      fs.mkdirSync(DIR, { recursive: true });
      const p = path.join(DIR, name);
      if (!fs.existsSync(p)) fs.writeFileSync(p, 'x');
      fs.utimesSync(p, at(iso), at(iso));
    };

    it('is the newest part or checksum + 7 days, as an ISO time', async () => {
      const { service } = setup();
      touch('0', '2026-12-10T10:00:00Z');
      touch('1', '2026-12-12T09:15:00Z');
      touch('0.sha256', '2026-12-11T00:00:00Z');
      const res = await service.checkExistingChunks(ID, UP, CASE, PATH, '4', caller);
      expect(res).toEqual({ max: 0, msg: 1, parts: [0, 1], expiresAt: '2026-12-19T09:15:00.000Z' });
    });

    it('uses UPLOAD_PARTS_RETENTION_DAYS when set', async () => {
      const { service } = setup(USER, { UPLOAD_PARTS_RETENTION_DAYS: '3' });
      touch('0', '2026-12-10T10:00:00Z');
      expect((await service.checkExistingChunks(ID, UP, CASE, PATH, '4', caller)).expiresAt).toBe('2026-12-13T10:00:00.000Z');
    });

    it('is the folder\'s own time + 7 days when it holds no part', async () => {
      const { service } = setup();
      fs.mkdirSync(DIR, { recursive: true });
      fs.utimesSync(DIR, at('2026-12-14T06:00:00Z'), at('2026-12-14T06:00:00Z'));
      expect((await service.checkExistingChunks(ID, UP, CASE, PATH, '4', caller)).expiresAt).toBe('2026-12-21T06:00:00.000Z');
    });

    it('is left out when the server holds nothing for the upload (a new file); the rest of the answer is as before', async () => {
      const { service } = setup();
      const res = await service.checkExistingChunks(ID, UP, CASE, PATH, '4', caller);
      expect(res).toEqual({ max: 0, msg: 1, parts: [] });
      expect('expiresAt' in res && res.expiresAt !== undefined).toBe(false);
    });
  });
});
