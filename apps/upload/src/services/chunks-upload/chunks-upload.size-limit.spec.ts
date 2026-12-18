/**
 * BT-6 (big tests 2026-12-18): only the page refused a file over 20 GB. A signed-in user sending to the server directly
 * could send any number of parts of any size and fill the disk. The server now refuses:
 *  - at status (start): more parts than the limit allows;
 *  - at upload-chunk: a part number beyond that, a part larger than the part limit, and any part while the disk has
 *    less free space than it must keep;
 *  - at complete-upload: a file over the limit (as announced, or as the parts add up), and a join the disk has no room for.
 * Limits come from the settings (UPLOAD_MAX_FILE_BYTES, UPLOAD_MAX_PART_BYTES, UPLOAD_MAX_PARTS, UPLOAD_MIN_FREE_BYTES);
 * here they are tiny so the parts can be a few bytes.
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
jest.mock('@app/global/utility/module-permission/case-keys', () => ({
  ...jest.requireActual('@app/global/utility/module-permission/case-keys'),
  assertCaseKeys: jest.fn(async () => undefined),
}));

import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { PayloadTooLargeException } from '@nestjs/common';

import { ChunksUploadService } from './chunks-upload.service';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '33333333-3333-4333-8333-333333333333';
const UD = '44444444-4444-4444-8444-444444444444';
const ID = 'file_0a1b2c3d4e5f.PDF_5b0c6a9e-1d2f-4a3b-8c4d-5e6f7a8b9c0d';
const NAME = 'file_0a1b2c3d4e5f';
const PATH = `doc/case${CASE}/${NAME}.PDF`;
const DIR = `assets/upload-chunks/${ID}`;
const caller = { userId: USER } as any;
// 20 bytes a file, 8 bytes a part, 4 parts.
const LIMITS = { UPLOAD_MAX_FILE_BYTES: '20', UPLOAD_MAX_PART_BYTES: '8', UPLOAD_MAX_PARTS: '4', UPLOAD_MIN_FREE_BYTES: '100' };

function completeBody(over: Record<string, unknown> = {}): any {
  return { identifier: ID, nUPid: UP, nUDid: UD, nCaseid: CASE, name: NAME, filetype: 'PDF', totalChunks: 2, filesize: 10, cFilename: 'a.pdf', ...over };
}

function setup(freeBytes = 1_000, env: Record<string, string> = LIMITS) {
  const store = new Map<string, string>();
  store.set(`upload-owner/${ID}`, JSON.stringify({ u: USER, c: CASE, p: PATH }));
  let claimed = false;
  const redis = {
    getValue: jest.fn(async (key: string) => store.get(key) ?? null),
    setValue: jest.fn(async (key: string, value: string) => { store.set(key, value); }),
    getMaxFromList: jest.fn(async () => -1),
    pushAndTrimList: jest.fn(async () => undefined),
    setValueIfAbsent: jest.fn(async (..._args: any[]) => {
      if (claimed) return false;
      claimed = true;
      return true;
    }),
    deleteValue: jest.fn(async (...keys: string[]) => { if (keys.includes(`upload-complete/${ID}`)) claimed = false; }),
  };
  const queue = () => ({ on: jest.fn(), add: jest.fn(async (..._args: any[]) => ({ id: 'j1' }) as any) });
  const sequenceMerge = queue();
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const config = { get: (k: string) => ({ ASSETS: './assets/', ...env } as Record<string, string>)[k] };
  const service = new ChunksUploadService(
    { tempChunkPath: 'assets/upload-chunks', redisKey: 'chunk/' } as any, redis as any, logs as any,
    queue() as any, sequenceMerge as any, queue() as any, queue() as any,
    config as any, { emit: jest.fn() } as any, {} as any, {} as any, {} as any,
  );
  const free = jest.fn(async () => freeBytes);
  service.diskSpace = { hasRoom: jest.fn(async (_dir: string, keep: number, more = 0) => (await free()) >= keep + more) } as any;
  return { service, redis, sequenceMerge, free };
}

function arrived(n: number, data: string): { path: string; size: number } {
  fs.mkdirSync(DIR, { recursive: true });
  const p = path.join(DIR, `${n}.${Math.random().toString(16).slice(2)}.part`);
  fs.writeFileSync(p, data);
  return { path: p, size: Buffer.byteLength(data) };
}
const send = (service: ChunksUploadService, n: number, data: string) =>
  service.saveChunk(arrived(n, data) as any, { identifier: ID, chunkNumber: String(n), nUPid: UP }, caller);
const held = () => (fs.existsSync(DIR) ? fs.readdirSync(DIR).sort() : []);
const hold = (...texts: string[]) => {
  fs.mkdirSync(DIR, { recursive: true });
  texts.forEach((t, n) => fs.writeFileSync(path.join(DIR, String(n)), t));
};
const statusOf = (error: any) => error?.getStatus?.();

describe('server-side size limits (BT-6)', () => {
  let home: string;
  let work: string;
  beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
    home = process.cwd();
  });
  afterAll(() => jest.restoreAllMocks());
  beforeEach(() => {
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-size-limit-'));
    process.chdir(work);
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  describe('upload-chunk', () => {
    it('keeps a part within every limit', async () => {
      const { service } = setup();
      await expect(send(service, 3, '12345678')).resolves.toEqual({ m: 1, i: '3' });
      expect(held()).toEqual(['3']);
    });

    it('refuses a part number the limit does not allow, and keeps nothing', async () => {
      const { service } = setup();
      const error = await send(service, 4, 'abc').catch(e => e);
      expect(error).toBeInstanceOf(PayloadTooLargeException);
      expect(error.message).toBe('This file has more parts than the 20 bytes limit allows.');
      expect(held()).toEqual([]);
    });

    it('refuses a part larger than the part limit, and keeps nothing', async () => {
      const { service } = setup();
      const error = await send(service, 0, '123456789').catch(e => e);
      expect(error).toBeInstanceOf(PayloadTooLargeException);
      expect(held()).toEqual([]);
    });

    it('refuses any part while the disk has less free space than it must keep, and keeps nothing', async () => {
      const { service } = setup(99);
      const error = await send(service, 0, 'abc').catch(e => e);
      expect(statusOf(error)).toBe(507);
      expect(error.message).toBe('The server is short of disk space. Try again later.');
      expect(held()).toEqual([]);
    });
  });

  describe('status', () => {
    it('refuses to open an upload of more parts than the limit allows', async () => {
      const { service, redis } = setup();
      const error = await service.checkExistingChunks(ID, UP, CASE, PATH, '5', caller).catch(e => e);
      expect(error).toBeInstanceOf(PayloadTooLargeException);
      expect(redis.setValue).not.toHaveBeenCalled(); // not claimed
    });

    it('opens an upload within the limit', async () => {
      const { service } = setup();
      await expect(service.checkExistingChunks(ID, UP, CASE, PATH, '4', caller)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
    });
  });

  describe('complete-upload', () => {
    it('joins a file within the limits, as before', async () => {
      const { service, sequenceMerge } = setup();
      hold('12345', '67890');
      await expect(service.completeUpload(completeBody(), caller)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
      expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
    });

    it('refuses a file announced over the limit before claiming it', async () => {
      const { service, redis, sequenceMerge } = setup();
      const error = await service.completeUpload(completeBody({ filesize: 21 }), caller).catch(e => e);
      expect(error).toBeInstanceOf(PayloadTooLargeException);
      expect(error.message).toBe('Larger than the 20 bytes limit set by your administrator.');
      expect(redis.setValueIfAbsent).not.toHaveBeenCalled();
      expect(sequenceMerge.add).not.toHaveBeenCalled();
    });

    it('refuses more parts than the limit allows before claiming it', async () => {
      const { service, redis } = setup();
      const error = await service.completeUpload(completeBody({ totalChunks: 5 }), caller).catch(e => e);
      expect(error).toBeInstanceOf(PayloadTooLargeException);
      expect(redis.setValueIfAbsent).not.toHaveBeenCalled();
    });

    it('refuses parts that add up to more than the limit even without an announced size, and frees the claim', async () => {
      const { service, redis, sequenceMerge } = setup();
      hold('12345678', '12345678', '12345');
      const error = await service.completeUpload(completeBody({ totalChunks: 3, filesize: undefined }), caller).catch(e => e);
      expect(error).toBeInstanceOf(PayloadTooLargeException);
      expect(sequenceMerge.add).not.toHaveBeenCalled();
      expect(redis.deleteValue).toHaveBeenCalledWith(`upload-complete/${ID}`);
    });

    it('refuses a join the disk has no room for (the file plus what must stay free), and frees the claim', async () => {
      const { service, redis, sequenceMerge } = setup(105);
      hold('12345', '67890');
      const error = await service.completeUpload(completeBody(), caller).catch(e => e);
      expect(statusOf(error)).toBe(507);
      expect(sequenceMerge.add).not.toHaveBeenCalled();
      expect(redis.deleteValue).toHaveBeenCalledWith(`upload-complete/${ID}`);
    });
  });
});
