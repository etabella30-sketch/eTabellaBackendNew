/**
 * BT-7 (big tests 2026-12-18): a restart while a file is being joined left its hidden temporary `.NAME.joining-<random>`
 * file beside the document for ever. Bull runs the join job again after the restart and the file is stored, but under a
 * new random temporary name, so the half-written one of the earlier try was never removed.
 *
 * Now the temporary name belongs to the join job (`.NAME.joining-job<id>`): the job's next try removes what its earlier
 * try left, and a job that Bull gives up on removes it too. Temporary files of other jobs are never touched, and a job id
 * that is not a plain name falls back to a random temporary name (as before).
 * Each test runs in its own empty temp working directory (the chunk root and ASSETS are relative to it, as in production).
 */
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';

import { FileMergeProcessor } from './file.specify.merge.processor';
import { UploadService } from '../upload.service';

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ID = 'file_9f8e7d6c5b4a.PDF_2b8c7a9e-4f1d-4c3a-9d2e-7a6b5c4d3e2f';
const NAME = 'file_9f8e7d6c5b4a.PDF';
const DOC = `doc/case${CASE}/${NAME}`;
const DIR = `assets/doc/case${CASE}`;
const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
const put = (rel: string, data: string | Buffer) => {
  fs.mkdirSync(path.dirname(rel), { recursive: true });
  fs.writeFileSync(rel, data);
};
const parts = (...texts: string[]) => texts.forEach((t, n) => put(`assets/upload-chunks/${ID}/${n}`, t));
const tempOf = (jobId: string | number) => `${DIR}/.${NAME}.joining-job${jobId}`;

describe('a join cut off by a restart leaves no temporary file (BT-7)', () => {
  let home: string;
  let work: string;
  let logs: { info: jest.Mock; error: jest.Mock; warn: jest.Mock };
  let utility: { emit: jest.Mock };
  let finalQueue: { add: jest.Mock };

  const processor = () => new FileMergeProcessor(new UploadService(config as any), {} as any, utility as any, finalQueue as any, config as any, logs as any);
  const joinJob = (id: string | number, extra: Record<string, unknown> = {}) => ({
    id,
    data: { fileId: ID, nUPid: 'up-1', startChunk: 0, endChunk: 2, path: DOC, strict: true, total: 3, expectedBytes: 10, ...extra },
  });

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
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-join-bt7-'));
    process.chdir(work);
    fs.mkdirSync(DIR, { recursive: true });
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  describe('joinWhole with the join job id', () => {
    it('removes what an earlier try of the same job left, and stores the whole file', async () => {
      parts('aaaa', 'bbbb', 'cc');
      put(tempOf(7), 'half-written by the try that a restart cut off');
      await processor().joinWhole(ID, DOC, 3, 10, '7');
      expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('aaaabbbbcc');
      expect(fs.readdirSync(DIR)).toEqual([NAME]);
      expect(logs.info).toHaveBeenCalledWith(expect.stringContaining(`.${NAME}.joining-job7`), expect.any(String));
    });

    it('never touches the temporary file of another job, or any other file beside the document', async () => {
      parts('aaaa', 'bbbb', 'cc');
      put(tempOf(8), 'another job is writing this');
      put(`${DIR}/.${NAME}.joining-0a1b2c3d4e5f`, 'random name of an earlier server');
      put(`${DIR}/file_other.PDF`, 'another document');
      await processor().joinWhole(ID, DOC, 3, 10, '7');
      expect(fs.readdirSync(DIR).sort()).toEqual([`.${NAME}.joining-0a1b2c3d4e5f`, `.${NAME}.joining-job8`, NAME, 'file_other.PDF'].sort());
      expect(fs.readFileSync(tempOf(8), 'utf8')).toBe('another job is writing this');
    });

    it('a failed try removes its own temporary file and leaves no document', async () => {
      parts('aaaa', 'bbbb');
      await expect(processor().joinWhole(ID, DOC, 3, 10, '7')).rejects.toThrow('Part 2 is missing');
      expect(fs.readdirSync(DIR)).toEqual([]);
    });

    it.each(['../x', 'a/b', '', 'a b', 'x'.repeat(65)])('a job id that is not a plain name (%j) falls back to a random temporary name', async (bad) => {
      parts('aaaa', 'bbbb', 'cc');
      put(`${DIR}/.${NAME}.joining-job`, 'not ours');
      await processor().joinWhole(ID, DOC, 3, 10, bad);
      expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('aaaabbbbcc');
      expect(fs.readdirSync(DIR).sort()).toEqual([`.${NAME}.joining-job`, NAME].sort());
    });

    it('without a job id it works as before (random temporary name, nothing else removed)', async () => {
      parts('aaaa', 'bbbb', 'cc');
      put(tempOf(7), 'left alone');
      await processor().joinWhole(ID, DOC, 3, 10);
      expect(fs.readdirSync(DIR).sort()).toEqual([`.${NAME}.joining-job7`, NAME].sort());
    });
  });

  describe('the join job', () => {
    it('passes its id, so its next try after a restart cleans up its earlier try', async () => {
      parts('aaaa', 'bbbb', 'cc');
      put(tempOf(42), 'half-written before the restart');
      await processor().handleSequentialChunkMerge(joinJob(42) as any);
      expect(fs.readFileSync(`assets/${DOC}`, 'utf8')).toBe('aaaabbbbcc');
      expect(fs.readdirSync(DIR)).toEqual([NAME]);
      expect(utility.emit).not.toHaveBeenCalled();
    });
  });

  describe('a join job Bull gives up on (for example after too many restarts)', () => {
    it('removes its temporary file and logs it', async () => {
      put(tempOf(42), 'half-written');
      await processor().onJoinFailed(joinJob(42) as any, new Error('job stalled more than allowable limit'));
      expect(fs.readdirSync(DIR)).toEqual([]);
      expect(logs.error).toHaveBeenCalledWith(expect.stringContaining('job stalled more than allowable limit'), `upload/up-1/${ID}`);
    });

    it('leaves the document and other temporary files alone', async () => {
      put(`assets/${DOC}`, 'stored');
      put(tempOf(43), 'another job');
      await processor().onJoinFailed(joinJob(42) as any, new Error('stalled'));
      expect(fs.readdirSync(DIR).sort()).toEqual([`.${NAME}.joining-job43`, NAME].sort());
    });

    it('never throws: no temporary file, no data, an unsafe path or id', async () => {
      const p = processor();
      await expect(p.onJoinFailed(joinJob(42) as any, new Error('x'))).resolves.toBeUndefined();
      await expect(p.onJoinFailed({ id: 1 } as any, new Error('x'))).resolves.toBeUndefined();
      await expect(p.onJoinFailed(null as any, null as any)).resolves.toBeUndefined();
      await expect(p.onJoinFailed(joinJob(42, { path: '../../etc/passwd' }) as any, new Error('x'))).resolves.toBeUndefined();
      await expect(p.onJoinFailed(joinJob('../x') as any, new Error('x'))).resolves.toBeUndefined();
    });
  });
});
