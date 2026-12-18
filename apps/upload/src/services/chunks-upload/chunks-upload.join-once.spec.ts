/**
 * Upload redesign Phase 1, item 4 (owner's choice 2026-12-17: join at the end).
 *  - A part is kept whole under its number: it arrives under a temporary name and is renamed once it is all there, so a
 *    part sent again replaces the earlier copy and a send cut off half-way never counts as a part.
 *  - Nothing is joined while the upload runs (the server used to join groups of 10 as they came in).
 *  - `complete-upload` joins the file once, from every part on disk, in order, and only when every part is there and
 *    they add up to the announced size; otherwise it answers 409 naming the missing parts, queues and counts nothing.
 *  - `status` lists the parts the server holds.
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
jest.mock('@app/global/utility/module-permission/case-keys', () => ({
  ...jest.requireActual('@app/global/utility/module-permission/case-keys'),
  assertCaseKeys: jest.fn(async () => undefined),
}));

import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { BadRequestException, ConflictException, ForbiddenException, ServiceUnavailableException } from '@nestjs/common';

import { ChunksUploadService } from './chunks-upload.service';

const USER = '11111111-1111-4111-8111-111111111111';
const OTHER = '99999999-9999-4999-8999-999999999999';
const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '33333333-3333-4333-8333-333333333333';
const UD = '44444444-4444-4444-8444-444444444444';
const ID = 'file_0a1b2c3d4e5f.PDF_5b0c6a9e-1d2f-4a3b-8c4d-5e6f7a8b9c0d';
const NAME = 'file_0a1b2c3d4e5f';
const PATH = `doc/case${CASE}/${NAME}.PDF`;
const DIR = `assets/upload-chunks/${ID}`;
const caller = { userId: USER } as any;

function completeBody(over: Record<string, unknown> = {}): any {
  return { identifier: ID, nUPid: UP, nUDid: UD, nCaseid: CASE, name: NAME, filetype: 'PDF', totalChunks: 3, filesize: 10, cFilename: 'a.pdf', ...over };
}

function setup(owner: string = USER) {
  const store = new Map<string, string>();
  store.set(`upload-owner/${ID}`, JSON.stringify({ u: owner, c: CASE, p: PATH }));
  let claimed = false;
  const redis = {
    getValue: jest.fn(async (key: string) => store.get(key) ?? null),
    setValue: jest.fn(async (key: string, value: string) => { store.set(key, value); }),
    getMaxFromList: jest.fn(async () => -1),
    pushAndTrimList: jest.fn(async () => undefined),
    getChunkArray: jest.fn(async () => []), // Redis lost its part list (restart, crash): the disk decides
    setChunkArray: jest.fn(async () => undefined),
    getChunkObject: jest.fn(async (_id: string, obj: any, groupSize: number) => obj ?? { maxChunk: groupSize, path: '' }),
    setChunkObject: jest.fn(async () => undefined),
    setValueIfAbsent: jest.fn(async (..._args: any[]) => {
      if (claimed) return false;
      claimed = true;
      return true;
    }),
    deleteValue: jest.fn(async (...keys: string[]) => { if (keys.includes(`upload-complete/${ID}`)) claimed = false; }),
    deleteChunks: jest.fn(async () => undefined),
    countInc: jest.fn(async (..._args: any[]) => 1),
  };
  const queue = () => ({ on: jest.fn(), add: jest.fn(async (..._args: any[]) => ({ id: 'j1' }) as any) });
  const fileMerge = queue();
  const sequenceMerge = queue();
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const service = new ChunksUploadService(
    { tempChunkPath: 'assets/upload-chunks', redisKey: 'chunk/' } as any, redis as any, logs as any,
    fileMerge as any, sequenceMerge as any, queue() as any, queue() as any,
    { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] } as any, { emit: jest.fn() } as any, {} as any, {} as any, {} as any,
  );
  return { service, redis, sequenceMerge, fileMerge, logs };
}

/** What multer leaves: the part under a temporary name in the upload's folder. */
function arrived(n: number, data: string): { path: string } {
  fs.mkdirSync(DIR, { recursive: true });
  const p = path.join(DIR, `${n}.${Math.random().toString(16).slice(2)}.part`);
  fs.writeFileSync(p, data);
  return { path: p };
}
const send = (service: ChunksUploadService, n: number, data: string, as: any = caller) =>
  service.saveChunk(arrived(n, data) as any, { identifier: ID, chunkNumber: String(n), nUPid: UP }, as);
const held = () => (fs.existsSync(DIR) ? fs.readdirSync(DIR).sort((a, b) => Number(a) - Number(b) || a.localeCompare(b)) : []);
const hold = (...texts: string[]) => {
  fs.mkdirSync(DIR, { recursive: true });
  texts.forEach((t, n) => t !== null && fs.writeFileSync(path.join(DIR, String(n)), t));
};

describe('join at the end (item 4)', () => {
  let home: string;
  let work: string;
  beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    home = process.cwd();
  });
  afterAll(() => jest.restoreAllMocks());
  beforeEach(() => {
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-join-once-'));
    process.chdir(work);
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  describe('upload-chunk', () => {
    it('keeps every part whole under its number and joins nothing while the upload runs', async () => {
      const { service, sequenceMerge, fileMerge } = setup();
      for (let n = 0; n < 12; n++) await expect(send(service, n, `p${n}`)).resolves.toEqual({ m: 1, i: String(n) });
      expect(held()).toEqual(['0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '10', '11']);
      expect(fs.readFileSync(path.join(DIR, '7'), 'utf8')).toBe('p7');
      expect(sequenceMerge.add).not.toHaveBeenCalled();
      expect(fileMerge.add).not.toHaveBeenCalled();
    });

    it('a part sent again replaces the earlier copy (never two copies, never joined twice)', async () => {
      const { service } = setup();
      await send(service, 3, 'first');
      await send(service, 3, 'again');
      expect(held()).toEqual(['3']);
      expect(fs.readFileSync(path.join(DIR, '3'), 'utf8')).toBe('again');
    });

    it('a Redis error while noting the part does not fail the part (the part on disk is what counts)', async () => {
      const { service, redis } = setup();
      const unhandled = jest.fn();
      process.on('unhandledRejection', unhandled);
      try {
        redis.pushAndTrimList.mockRejectedValueOnce(new Error('redis down'));
        await expect(send(service, 0, 'p0')).resolves.toEqual({ m: 1, i: '0' });
        await new Promise((r) => setImmediate(r));
        expect(unhandled).not.toHaveBeenCalled();
        expect(held()).toEqual(['0']);
      } finally {
        process.off('unhandledRejection', unhandled);
      }
    });

    it('a part of someone else\'s upload is refused and leaves nothing behind', async () => {
      const { service } = setup(OTHER);
      await expect(send(service, 0, 'x')).rejects.toBeInstanceOf(ForbiddenException);
      expect(held()).toEqual([]);
    });

    it('a part with a bad number is refused and leaves nothing behind', async () => {
      const { service } = setup();
      const file = arrived(0, 'x');
      await expect(service.saveChunk(file as any, { identifier: ID, chunkNumber: '1x', nUPid: UP }, caller)).rejects.toBeInstanceOf(BadRequestException);
      expect(held()).toEqual([]);
    });

    it('a file that is not in the upload\'s own folder is not taken as its part', async () => {
      const { service } = setup();
      fs.mkdirSync('elsewhere', { recursive: true });
      fs.writeFileSync('elsewhere/0.abc.part', 'x');
      await expect(service.saveChunk({ path: 'elsewhere/0.abc.part' } as any, { identifier: ID, chunkNumber: '0', nUPid: UP }, caller)).rejects.toBeInstanceOf(BadRequestException);
      expect(held()).toEqual([]);
    });
  });

  describe('complete-upload', () => {
    it('with every part there and the right size: one job joins the whole file, parts 0 to the last, strictly', async () => {
      const { service, sequenceMerge, redis } = setup();
      hold('aaaa', 'bbbb', 'cc');
      await expect(service.completeUpload(completeBody(), caller)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
      expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
      expect(sequenceMerge.add.mock.calls[0][0]).toEqual(expect.objectContaining({
        fileId: ID, path: PATH, startChunk: 0, endChunk: 2, total: 3, strict: true, expectedBytes: 10, nMasterid: USER, nUPid: UP,
        body: expect.objectContaining({ identifier: ID }),
      }));
      expect(redis.countInc).toHaveBeenCalledTimes(1);
    });

    it('with a part missing: 409 naming it; nothing queued or counted; the claim released so it can be completed later', async () => {
      const { service, sequenceMerge, redis } = setup();
      hold('aaaa');
      fs.writeFileSync(path.join(DIR, '2'), 'cc');
      const error = await service.completeUpload(completeBody(), caller).catch(e => e);
      expect(error).toBeInstanceOf(ConflictException);
      expect(error.getResponse()).toEqual(expect.objectContaining({ statusCode: 409, missing: [1], message: expect.stringMatching(/missing 1 of 3 parts/) }));
      expect(sequenceMerge.add).not.toHaveBeenCalled();
      expect(redis.countInc).not.toHaveBeenCalled();
      expect(redis.deleteValue).toHaveBeenCalledWith(`upload-complete/${ID}`);
      // once the part is there, completing works
      fs.writeFileSync(path.join(DIR, '1'), 'bbbb');
      await expect(service.completeUpload(completeBody(), caller)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
      expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
    });

    it('with parts that do not add up to the announced size: 409; nothing queued', async () => {
      const { service, sequenceMerge } = setup();
      hold('aaaa', 'bbb', 'cc');
      const error = await service.completeUpload(completeBody(), caller).catch(e => e);
      expect(error).toBeInstanceOf(ConflictException);
      expect(error.getResponse().message).toMatch(/9 bytes, not 10/);
      expect(sequenceMerge.add).not.toHaveBeenCalled();
    });

    it('a part still arriving (temporary name) is not counted as there', async () => {
      const { service, sequenceMerge } = setup();
      hold('aaaa', 'bbbb');
      fs.writeFileSync(path.join(DIR, '2.1f2e.part'), 'cc');
      await expect(service.completeUpload(completeBody(), caller)).rejects.toBeInstanceOf(ConflictException);
      expect(sequenceMerge.add).not.toHaveBeenCalled();
    });

    it('when the parts cannot be read: 503 (the page retries); the claim released; nothing queued', async () => {
      const { service, sequenceMerge, redis } = setup();
      fs.mkdirSync('assets/upload-chunks', { recursive: true });
      fs.writeFileSync(DIR, 'not a folder');
      await expect(service.completeUpload(completeBody(), caller)).rejects.toBeInstanceOf(ServiceUnavailableException);
      expect(sequenceMerge.add).not.toHaveBeenCalled();
      expect(redis.deleteValue).toHaveBeenCalledWith(`upload-complete/${ID}`);
    });

    it('a repeat after it was started still queues nothing (P0-F2)', async () => {
      const { service, sequenceMerge } = setup();
      hold('aaaa', 'bbbb', 'cc');
      await service.completeUpload(completeBody(), caller);
      await expect(service.completeUpload(completeBody(), caller)).resolves.toEqual({ msg: 1, value: 'Merge already started' });
      expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
    });
  });

  describe('status', () => {
    it('lists the parts the server holds (whole ones only)', async () => {
      const { service } = setup();
      hold('aaaa', 'bbbb');
      fs.writeFileSync(path.join(DIR, '5'), 'x');
      fs.writeFileSync(path.join(DIR, '3.9a.part'), 'x');
      const res = await service.checkExistingChunks(ID, UP, CASE, PATH, '6', caller);
      expect(res.parts).toEqual([0, 1, 5]);
      expect(res.msg).toBe(1);
    });

    it('lists nothing for an upload with no parts yet', async () => {
      const { service } = setup();
      expect((await service.checkExistingChunks(ID, UP, CASE, PATH, '6', caller)).parts).toEqual([]);
    });
  });
});
