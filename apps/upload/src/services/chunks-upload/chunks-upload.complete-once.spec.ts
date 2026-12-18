/**
 * Upload redesign Phase 1, findings P0-F3 and P0-F2: `complete-upload`
 *  - after the upload service restarted (nothing in memory) still queues the join, with the path the upload was
 *    opened for (P0-F3: it used to be dropped silently while the page was told "Merge started"); since item 4 the
 *    parts on disk, not Redis, are the record of what arrived;
 *  - is acted on once per upload: a repeat, or two at the same moment, queue nothing more and do not count the file
 *    again in its batch (P0-F2);
 *  - when the join cannot be queued, answers 503 (the page retries) and keeps everything needed for that retry.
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
import { ServiceUnavailableException } from '@nestjs/common';
import { ChunksUploadService } from './chunks-upload.service';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '33333333-3333-4333-8333-333333333333';
const UD = '44444444-4444-4444-8444-444444444444';
const ID = 'file_0a1b2c3d4e5f.PDF_5b0c6a9e-1d2f-4a3b-8c4d-5e6f7a8b9c0d';
const NAME = 'file_0a1b2c3d4e5f';
const PATH = `doc/case${CASE}/${NAME}.PDF`;
const DIR = `assets/upload-chunks/${ID}`;

function body(): any {
  return { identifier: ID, nUPid: UP, nUDid: UD, nCaseid: CASE, name: NAME, filetype: 'PDF', totalChunks: 3, filesize: 10, cFilename: 'big.pdf' };
}

/** Every part of the upload, on disk (what the server holds once the page sent them all). */
function holdParts() {
  fs.mkdirSync(DIR, { recursive: true });
  ['aaaa', 'bbbb', 'cc'].forEach((t, n) => fs.writeFileSync(path.join(DIR, String(n)), t));
}

function setup(options: { claimed?: boolean; queueFails?: boolean } = {}) {
  const store = new Map<string, string>();
  store.set(`upload-owner/${ID}`, JSON.stringify({ u: USER, c: CASE, p: PATH }));
  let claimedAlready = !!options.claimed;
  const redis = {
    getValue: jest.fn(async (key: string) => store.get(key) ?? null),
    // Redis lost the group-join records (restart, crash): they decide nothing any more
    getChunkArray: jest.fn(async () => []),
    getChunkObject: jest.fn(async (_id: string, obj: any, groupSize: number) => obj ?? { maxChunk: groupSize, path: '' }),
    setValueIfAbsent: jest.fn(async (..._args: any[]) => {
      if (claimedAlready) return false;
      claimedAlready = true;
      return true;
    }),
    // releasing the claim key frees the upload for a retry, as in Redis
    deleteValue: jest.fn(async (...keys: string[]) => { if (keys.includes(`upload-complete/${ID}`)) claimedAlready = false; }),
    deleteChunks: jest.fn(async () => undefined),
    countInc: jest.fn(async (..._args: any[]) => 1),
  };
  const queue = () => ({ on: jest.fn(), add: jest.fn(async (..._args: any[]) => ({ id: 'j1' }) as any) });
  const fileMerge = queue();
  const sequenceMerge = queue();
  if (options.queueFails) sequenceMerge.add.mockRejectedValue(new Error('redis down'));
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const service = new ChunksUploadService(
    { tempChunkPath: 'assets/upload-chunks' } as any, redis as any, logs as any,
    fileMerge as any, sequenceMerge as any, queue() as any, queue() as any,
    { get: jest.fn() } as any, { emit: jest.fn() } as any, {} as any, {} as any, {} as any,
  );
  return { service, redis, sequenceMerge, logs };
}

describe('complete-upload after a restart and when repeated (P0-F3, P0-F2)', () => {
  let home: string;
  let work: string;
  beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    home = process.cwd();
  });
  afterAll(() => jest.restoreAllMocks());
  beforeEach(() => {
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-complete-once-'));
    process.chdir(work);
    holdParts();
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  it('after a restart (nothing in memory, nothing in Redis but the upload record) queues the join of every part on disk, into the opened path', async () => {
    const { service, sequenceMerge, redis } = setup();
    await expect(service.completeUpload(body(), { userId: USER } as any)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
    expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
    expect(sequenceMerge.add.mock.calls[0][0]).toEqual(expect.objectContaining({ startChunk: 0, endChunk: 2, total: 3, strict: true, fileId: ID, path: PATH, body: expect.objectContaining({ identifier: ID }) }));
    expect(redis.countInc).toHaveBeenCalledTimes(1);
    expect(redis.countInc).toHaveBeenCalledWith(`task:${UP}:count`);
  });

  it('claims the upload once, under its own key, for a day', async () => {
    const { service, redis } = setup();
    await service.completeUpload(body(), { userId: USER } as any);
    expect(redis.setValueIfAbsent).toHaveBeenCalledWith(`upload-complete/${ID}`, expect.any(String), 86400);
  });

  it('a second complete for the same upload queues nothing and does not count the file again', async () => {
    const { service, sequenceMerge, redis } = setup();
    await service.completeUpload(body(), { userId: USER } as any);
    const again = await service.completeUpload(body(), { userId: USER } as any);
    expect(again).toEqual(expect.objectContaining({ msg: 1 }));
    expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
    expect(redis.countInc).toHaveBeenCalledTimes(1);
  });

  it('a complete that finds the upload already claimed (two at once) queues nothing', async () => {
    const { service, sequenceMerge, redis } = setup({ claimed: true });
    await expect(service.completeUpload(body(), { userId: USER } as any)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
    expect(sequenceMerge.add).not.toHaveBeenCalled();
    expect(redis.countInc).not.toHaveBeenCalled();
    expect(redis.deleteChunks).not.toHaveBeenCalled();
  });

  it('when the join cannot be queued: 503, claim released, not counted, parts kept for the retry', async () => {
    const { service, redis, logs } = setup({ queueFails: true });
    await expect(service.completeUpload(body(), { userId: USER } as any)).rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(redis.deleteValue).toHaveBeenCalledWith(`upload-complete/${ID}`);
    expect(redis.countInc).not.toHaveBeenCalled();
    expect(redis.deleteChunks).not.toHaveBeenCalled();
    expect(fs.readdirSync(DIR).sort()).toEqual(['0', '1', '2']);
    expect(logs.error).toHaveBeenCalled();
  });

  it('when the parts cannot be read: 503 and the claim released (a retry is not told "already started")', async () => {
    const { service, redis, sequenceMerge } = setup();
    fs.rmSync(DIR, { recursive: true });
    fs.writeFileSync(DIR, 'not a folder');
    await expect(service.completeUpload(body(), { userId: USER } as any)).rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(redis.deleteValue).toHaveBeenCalledWith(`upload-complete/${ID}`);
    expect(sequenceMerge.add).not.toHaveBeenCalled();
    fs.rmSync(DIR);
    holdParts();
    await expect(service.completeUpload(body(), { userId: USER } as any)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
    expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
  });

  it('a retry after a failed queueing goes through', async () => {
    const { service, sequenceMerge } = setup({ queueFails: true });
    await expect(service.completeUpload(body(), { userId: USER } as any)).rejects.toBeInstanceOf(ServiceUnavailableException);
    sequenceMerge.add.mockResolvedValue({ id: 'j2' } as any);
    await expect(service.completeUpload(body(), { userId: USER } as any)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
    expect(sequenceMerge.add).toHaveBeenCalledTimes(2);
  });
});
