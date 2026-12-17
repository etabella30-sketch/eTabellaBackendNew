/**
 * Upload redesign Phase 1, G1: the join checks every part against the checksum it arrived with.
 *  - a part whose checksum was kept (`<n>.sha256`) is hashed while it is copied; a part that no longer matches fails the
 *    join and no document appears (the parts stay, so the page can send that part again);
 *  - a part with no checksum kept (today's page) is joined as before;
 *  - the SHA-256 of the whole joined file is computed during the same copy and written to the upload's log.
 * Each test runs in its own empty temp working directory (the chunk root and ASSETS are relative to it, as in production).
 */
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { createHash } from 'crypto';

import { FileMergeProcessor } from './file.specify.merge.processor';
import { UploadService } from '../upload.service';

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ID = 'file_9f8e7d6c5b4a.PDF_2b8c7a9e-4f1d-4c3a-9d2e-7a6b5c4d3e2f';
const DOC = `doc/case${CASE}/file_9f8e7d6c5b4a.PDF`;
const CHUNKS = `assets/upload-chunks/${ID}`;
const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
const sha = (data: string | Buffer) => createHash('sha256').update(data).digest('hex');
const put = (rel: string, data: string | Buffer) => {
  fs.mkdirSync(path.dirname(rel), { recursive: true });
  fs.writeFileSync(rel, data);
};
/** Parts with the checksum each arrived with. */
const partsWithSums = (...texts: string[]) => texts.forEach((t, n) => {
  put(`${CHUNKS}/${n}`, t);
  put(`${CHUNKS}/${n}.sha256`, sha(t));
});

describe('the join checks the part checksums (G1)', () => {
  let home: string;
  let work: string;
  let logs: { info: jest.Mock; error: jest.Mock; warn: jest.Mock };
  let utility: { emit: jest.Mock };
  let finalQueue: { add: jest.Mock };

  const processor = () => new FileMergeProcessor(new UploadService(config as any), {} as any, utility as any, finalQueue as any, config as any, logs as any);

  beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
    jest.spyOn(console, 'warn').mockImplementation(() => undefined);
    home = process.cwd();
  });
  afterAll(() => jest.restoreAllMocks());
  beforeEach(() => {
    logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
    utility = { emit: jest.fn() };
    finalQueue = { add: jest.fn(async () => ({ id: 'f1' })) };
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-join-sum-'));
    process.chdir(work);
    fs.mkdirSync(`assets/doc/case${CASE}`, { recursive: true });
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  it('joins parts that match their checksums, and answers the size and SHA-256 of the whole file', async () => {
    partsWithSums('aaaa', 'bbbb', 'cc');
    await expect(processor().joinWhole(ID, DOC, 3, 10)).resolves.toEqual({ bytes: 10, sha256: sha('aaaabbbbcc') });
    expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('aaaabbbbcc');
  });

  it('fails when a part no longer matches the checksum it arrived with: no document, every part and checksum kept', async () => {
    partsWithSums('aaaa', 'bbbb', 'cc');
    put(`${CHUNKS}/1`, 'bxbb'); // changed on disk after it was accepted
    await expect(processor().joinWhole(ID, DOC, 3, 10)).rejects.toThrow(/Part 1 does not match the checksum it arrived with/);
    expect(fs.readdirSync(`assets/doc/case${CASE}`)).toEqual([]);
    expect(fs.readdirSync(CHUNKS).sort()).toEqual(['0', '0.sha256', '1', '1.sha256', '2', '2.sha256']);
  });

  it('fails when the checksum kept for a part is not a checksum (never joined unchecked)', async () => {
    partsWithSums('aaaa', 'bb');
    put(`${CHUNKS}/0.sha256`, 'garbled');
    await expect(processor().joinWhole(ID, DOC, 2, 6)).rejects.toThrow(/not valid/);
    expect(fs.readdirSync(`assets/doc/case${CASE}`)).toEqual([]);
  });

  it('joins parts with no checksum kept as before (today\'s page), and still answers the SHA-256', async () => {
    put(`${CHUNKS}/0`, 'aaaa');
    put(`${CHUNKS}/1`, 'bb');
    put(`${CHUNKS}/1.sha256`, sha('bb')); // some parts with, some without
    await expect(processor().joinWhole(ID, DOC, 2, 6)).resolves.toEqual({ bytes: 6, sha256: sha('aaaabb') });
  });

  it('the SHA-256 of a file larger than one read buffer is that of all its bytes, in order', async () => {
    const a = Buffer.alloc(4 * 1024 * 1024 + 3, 1);
    const b = Buffer.alloc(1024 * 1024 + 5, 2);
    put(`${CHUNKS}/0`, a);
    put(`${CHUNKS}/0.sha256`, sha(a));
    put(`${CHUNKS}/1`, b);
    put(`${CHUNKS}/1.sha256`, sha(b));
    const whole = Buffer.concat([a, b]);
    await expect(processor().joinWhole(ID, DOC, 2, whole.length)).resolves.toEqual({ bytes: whole.length, sha256: sha(whole) });
  }, 30000); // 5 MB written and read back: more than Jest's 5 s default on a loaded machine

  it('the join job writes the size and SHA-256 of the joined file to the upload\'s log, then hands it on', async () => {
    partsWithSums('aaaa', 'bb');
    const body = { identifier: ID };
    await processor().handleSequentialChunkMerge({ data: { fileId: ID, nUPid: 'u', startChunk: 0, endChunk: 1, total: 2, strict: true, expectedBytes: 6, body, path: DOC, nMasterid: 'm' } } as any);
    expect(logs.info).toHaveBeenCalledWith(`Joined file: 6 bytes, sha256 ${sha('aaaabb')}`, `upload/u/${ID}`);
    expect(finalQueue.add).toHaveBeenCalledWith(body, expect.anything());
  });

  it('a join job whose part fails its checksum does not reach the final step, and says the join failed to its user', async () => {
    partsWithSums('aaaa', 'bb');
    put(`${CHUNKS}/0`, 'aaab');
    await processor().handleSequentialChunkMerge({ data: { fileId: ID, nUPid: 'u', startChunk: 0, endChunk: 1, total: 2, strict: true, expectedBytes: 6, body: { identifier: ID }, path: DOC, nMasterid: 'm' } } as any);
    expect(finalQueue.add).not.toHaveBeenCalled();
    expect(utility.emit).toHaveBeenCalledWith({ event: 'MERGING-FAILED', data: { identifier: ID, nMasterid: 'm' } });
    expect(logs.error).toHaveBeenCalledWith(expect.stringMatching(/Part 0 does not match/), `upload/u/${ID}`);
    expect(fs.existsSync(`assets/${DOC}`)).toBe(false);
  });
});
