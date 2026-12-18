/**
 * Upload redesign Phase 1, item 4: a file is joined once, after its last part arrived, from every part in order.
 *  - a missing part fails the join (it used to be skipped with a warning, storing the file short);
 *  - the result must have exactly the announced size, or the join fails;
 *  - the document appears only when it is whole (written beside it, then renamed);
 *  - the parts stay until the final step removes the folder, so a failed join can run again.
 * Each test runs in its own empty temp working directory (the chunk root and ASSETS are relative to it, as in production).
 */
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';

import { FileMergeProcessor } from './file.specify.merge.processor';
import { SequenceMergeProcessor } from './sequential.merge.processor';
import { UploadService } from '../upload.service';

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ID = 'file_9f8e7d6c5b4a.PDF_2b8c7a9e-4f1d-4c3a-9d2e-7a6b5c4d3e2f';
const DOC = `doc/case${CASE}/file_9f8e7d6c5b4a.PDF`;
const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
const put = (rel: string, data: string | Buffer) => {
  fs.mkdirSync(path.dirname(rel), { recursive: true });
  fs.writeFileSync(rel, data);
};
const parts = (...texts: string[]) => texts.forEach((t, n) => put(`assets/upload-chunks/${ID}/${n}`, t));

describe('joining a whole file once (item 4)', () => {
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
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-join-'));
    process.chdir(work);
    fs.mkdirSync(`assets/doc/case${CASE}`, { recursive: true });
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  describe('joinWhole', () => {
    it('joins every part in order into the document, and leaves the parts for the final step', async () => {
      parts('aaaa', 'bbbb', 'cc');
      await processor().joinWhole(ID, DOC, 3, 10);
      expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('aaaabbbbcc');
      expect(fs.readdirSync(`assets/upload-chunks/${ID}`).sort()).toEqual(['0', '1', '2']);
      expect(fs.readdirSync(`assets/doc/case${CASE}`)).toEqual([path.basename(DOC)]);
    });

    it('joins parts in number order, not in the order the disk lists them', async () => {
      const texts = Array.from({ length: 12 }, (_, n) => String.fromCharCode(65 + n));
      parts(...texts);
      await processor().joinWhole(ID, DOC, 12, 12);
      expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('ABCDEFGHIJKL');
    });

    it('fails on a missing part instead of skipping it: no document, every part kept', async () => {
      put(`assets/upload-chunks/${ID}/0`, 'aaaa');
      put(`assets/upload-chunks/${ID}/2`, 'cc');
      await expect(processor().joinWhole(ID, DOC, 3, 10)).rejects.toThrow(/Part 1 is missing/);
      expect(fs.existsSync(`assets/${DOC}`)).toBe(false);
      expect(fs.readdirSync(`assets/doc/case${CASE}`)).toEqual([]);
      expect(fs.readdirSync(`assets/upload-chunks/${ID}`).sort()).toEqual(['0', '2']);
    });

    it('fails when the result is not the announced size: no document', async () => {
      parts('aaaa', 'bbb', 'cc');
      await expect(processor().joinWhole(ID, DOC, 3, 10)).rejects.toThrow(/9 bytes, expected 10/);
      expect(fs.readdirSync(`assets/doc/case${CASE}`)).toEqual([]);
    });

    it('can run again after a failure and then makes the whole file once (nothing appended twice)', async () => {
      put(`assets/upload-chunks/${ID}/0`, 'aaaa');
      await expect(processor().joinWhole(ID, DOC, 2, 6)).rejects.toThrow();
      put(`assets/upload-chunks/${ID}/1`, 'bb');
      await processor().joinWhole(ID, DOC, 2, 6);
      await processor().joinWhole(ID, DOC, 2, 6);
      expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('aaaabb');
    });

    it('keeps the bytes exactly (binary parts)', async () => {
      const a = Buffer.from([0, 255, 10, 13, 0]);
      const b = Buffer.from([1, 2, 3]);
      put(`assets/upload-chunks/${ID}/0`, a);
      put(`assets/upload-chunks/${ID}/1`, b);
      await processor().joinWhole(ID, DOC, 2, 8);
      expect(fs.readFileSync(`assets/${DOC}`).equals(Buffer.concat([a, b]))).toBe(true);
    });

    it('refuses an unsafe identifier or document path, touching nothing', async () => {
      parts('aaaa');
      await expect(processor().joinWhole('../x', DOC, 1, 4)).rejects.toThrow(/Unsafe/);
      await expect(processor().joinWhole(ID, 'doc/../../etc/passwd', 1, 4)).rejects.toThrow(/Unsafe/);
      expect(fs.readdirSync(`assets/doc/case${CASE}`)).toEqual([]);
    });
  });

  describe('the join job', () => {
    it('a whole-file job joins strictly, then hands the file to the final step', async () => {
      parts('aaaa', 'bb');
      const body = { identifier: ID };
      await processor().handleSequentialChunkMerge({ data: { fileId: ID, nUPid: 'u', startChunk: 0, endChunk: 1, total: 2, strict: true, expectedBytes: 6, body, path: DOC, nMasterid: 'm' } } as any);
      expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('aaaabb');
      expect(finalQueue.add).toHaveBeenCalledWith(body, expect.anything());
    });

    it('a whole-file job with a missing part does not reach the final step, and says the join failed to its user', async () => {
      put(`assets/upload-chunks/${ID}/0`, 'aaaa');
      await processor().handleSequentialChunkMerge({ data: { fileId: ID, nUPid: 'u', startChunk: 0, endChunk: 1, total: 2, strict: true, expectedBytes: 6, body: { identifier: ID }, path: DOC, nMasterid: 'm' } } as any);
      expect(finalQueue.add).not.toHaveBeenCalled();
      expect(utility.emit).toHaveBeenCalledWith({ event: 'MERGING-FAILED', data: { identifier: ID, nMasterid: 'm' } });
      expect(fs.existsSync(`assets/${DOC}`)).toBe(false);
    });

    it('a group job queued by the earlier server (no strict flag) still appends as before', async () => {
      parts('aa', 'bb');
      await processor().handleSequentialChunkMerge({ data: { fileId: ID, nUPid: 'u', startChunk: 0, endChunk: 1, body: null, path: DOC } } as any);
      expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('aabb');
    });
  });

  describe('the hand-over queue', () => {
    it('passes everything on, including the strict flag, the size and the user', async () => {
      const next = { add: jest.fn(async () => ({ id: 'n1' })) };
      const seq = new SequenceMergeProcessor({} as any, { info: jest.fn(), error: jest.fn() } as any, next as any);
      const data = { fileId: ID, nUPid: 'u', startChunk: 0, endChunk: 1, total: 2, strict: true, expectedBytes: 6, body: { identifier: ID }, path: DOC, nMasterid: 'm' };
      await seq.handleFileMerge({ data } as any);
      expect(next.add).toHaveBeenCalledWith('merge', data);
    });
  });
});
