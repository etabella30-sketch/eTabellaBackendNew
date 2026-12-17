import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';

// Upload plan 2026-12-17 section 6 (D4): where the upload app tells UploadRuns about a batch. Each hook is a side line:
// a Processes failure (a hook that throws or rejects) must never change what the upload route or job does.
// Since Phase 1 (item 4) the parts on disk are the record of what arrived: a part arrives as `<n>.<hex>.part` and is kept
// as `<n>` once accepted, and complete-upload claims the file once and queues one whole-file join only when every part
// is there. The upload tests below run in their own empty temp working directory (the chunk root is relative to it).

jest.mock('../../auth/upload-access', () => ({
  ...jest.requireActual('../../auth/upload-access'),
  assertUploadCaseAccess: jest.fn(async () => undefined),
  assertUploadWithinLimit: jest.fn(async () => undefined),
  assertCanUseUploadJobs: jest.fn(async () => undefined),
  assertUploadJobsAccess: jest.fn(async () => undefined),
}));
jest.mock('@app/global/utility/module-permission/module-permission', () => ({
  ...jest.requireActual('@app/global/utility/module-permission/module-permission'),
  assertUploadAllowed: jest.fn(async () => undefined),
}));

import { BadRequestException, ConflictException, ForbiddenException } from '@nestjs/common';
import * as access from '../../auth/upload-access';
import { ChunksUploadService } from '../chunks-upload/chunks-upload.service';
import { MergeProcessor } from '../../processor/merge.processor';
import { UnzipProcessor } from '../../processor/unzip.processor';
import { FileMergeProcessor } from '../../processor/file.specify.merge.processor';
import { ZipService } from '../zip/zip.service';
import { UploadService } from '../../upload.service';
import { track } from './upload-runs';

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const SECTION = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const FOLDER = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const UPID = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';
const UDID = '33333333-3333-4333-8333-333333333333';
const DOC = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const ID = 'Statement.pdf_2b8c7a9e-4f1d-4c3a-9d2e-7a6b5c4d3e2f';
const CHUNKS = `assets/upload-chunks/${ID}`;
const DOC_PATH = `doc/case${CASE}/file_1.pdf`;

const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn(), report: jest.fn() };

function fakeRuns() {
  return {
    batchStarted: jest.fn(async () => undefined), fileSent: jest.fn(async () => undefined), fileStored: jest.fn(async () => undefined),
    fileFailed: jest.fn(async () => undefined), zipQueued: jest.fn(async () => undefined), zipProgress: jest.fn(async () => undefined),
    zipFinished: jest.fn(async () => undefined), pageDone: jest.fn(async () => undefined), touch: jest.fn(),
  };
}

/** Every hook throws at once and rejects: the work must go on as without Processes. */
function brokenRuns() {
  const boom = () => { throw new Error('processes down'); };
  return {
    batchStarted: jest.fn(boom), fileSent: jest.fn(async () => { throw new Error('processes down'); }), fileStored: jest.fn(boom),
    fileFailed: jest.fn(boom), zipQueued: jest.fn(boom), zipProgress: jest.fn(boom), zipFinished: jest.fn(boom), pageDone: jest.fn(boom),
    touch: jest.fn(boom),
  };
}

/** Runs each test of the block in its own empty temp working directory. */
function inTempWorkingDirectory(prefix: string) {
  let home: string;
  let work: string;
  beforeEach(() => {
    home = process.cwd();
    work = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
    process.chdir(work);
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });
}

/** The parts the server keeps once accepted: part `n` as `<chunk folder>/<n>`. */
function holdParts(...texts: string[]) {
  fs.mkdirSync(CHUNKS, { recursive: true });
  texts.forEach((t, n) => fs.writeFileSync(path.join(CHUNKS, String(n)), t));
}

describe('track: a Processes hook never reaches the upload', () => {
  it('swallows a throw and a rejection', async () => {
    expect(() => track(() => { throw new Error('x'); })).not.toThrow();
    expect(() => track(() => Promise.reject(new Error('y')))).not.toThrow();
    expect(() => track(() => undefined)).not.toThrow();
    await new Promise(r => setImmediate(r));
  });
});

describe('ChunksUploadService tells UploadRuns about the batch', () => {
  const queue = () => ({ on: jest.fn(), add: jest.fn(async () => ({ id: 1 })), clean: jest.fn(async () => []) });
  let redis: Record<string, jest.Mock>;
  let sequenceMerge: ReturnType<typeof queue>;
  const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };

  inTempWorkingDirectory('upload-runs-chunks-');

  const make = (runs: unknown) => {
    // P0-F2: complete-upload claims the file once (Redis SET NX); releasing the claim key frees it again, as in Redis.
    let claimed = false;
    redis = {
      getValue: jest.fn(async (k: string) => (k === `upload-owner/${ID}` ? JSON.stringify({ u: USER, c: CASE, p: DOC_PATH }) : null)),
      setValue: jest.fn(async () => undefined), count: jest.fn(async () => 1),
      deleteValue: jest.fn(async (...keys: string[]) => { if (keys.includes(`upload-complete/${ID}`)) claimed = false; }),
      setValueIfAbsent: jest.fn(async () => {
        if (claimed) return false;
        claimed = true;
        return true;
      }),
      countInc: jest.fn(async () => 1), deleteChunks: jest.fn(async () => undefined), pushAndTrimList: jest.fn(async () => undefined),
      getChunkArray: jest.fn(async () => [0, 1]), getChunkObject: jest.fn(async () => ({ maxChunk: 10, path: DOC_PATH })),
      setChunkArray: jest.fn(async () => undefined), setChunkObject: jest.fn(async () => undefined),
    };
    sequenceMerge = queue();
    return new ChunksUploadService(new UploadService(config as any), redis as any, logs as any, queue() as any, sequenceMerge as any,
      queue() as any, queue() as any, config as any, { emit: jest.fn() } as any, {} as any, { rowQuery: jest.fn() } as any,
      { check: jest.fn() } as any, runs as any);
  };

  /** What multer leaves for part `n` while it arrives: `<n>.<hex>.part` in the upload's own folder. */
  const arriving = (n: number) => {
    fs.mkdirSync(CHUNKS, { recursive: true });
    const p = path.join(CHUNKS, `${n}.0a1b2c.part`);
    fs.writeFileSync(p, 'part');
    return { fieldname: 'file', path: p } as any;
  };

  // two parts, 10 bytes: holdParts('aaaaa', 'bbbbb') is the whole file
  const complete = {
    identifier: ID, nUPid: UPID, nUDid: UDID, name: 'file_1', filetype: 'pdf', cFilename: 'Statement.pdf', totalChunks: 2, filesize: 10,
    nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nBundledetailid: null, bIsconvert: true, converttype: 'C', bIsocr: true, nOcrtype: 0,
  };
  const sent = {
    identifier: ID, name: 'Statement.pdf', nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER, convert: true, ocr: true,
  };

  beforeEach(() => jest.clearAllMocks());

  it('set-upload-status announces the batch with its total and the signed-in user', async () => {
    const runs = fakeRuns();
    await expect(make(runs).setUploadStatus({ nUPid: UPID, nTotal: 4 } as any, { userId: USER })).resolves.toEqual({ msg: 1 });
    expect(runs.batchStarted).toHaveBeenCalledWith(UPID, 4, USER);
  });

  it('a refused set-upload-status announces nothing', async () => {
    const runs = fakeRuns();
    (access.assertCanUseUploadJobs as jest.Mock).mockRejectedValueOnce(new ForbiddenException('no'));
    await expect(make(runs).setUploadStatus({ nUPid: UPID, nTotal: 4 } as any, { userId: USER })).rejects.toThrow('no');
    expect(runs.batchStarted).not.toHaveBeenCalled();
  });

  it('complete-upload tells the file arrived: its name, where it goes, who, conversion and OCR', async () => {
    const runs = fakeRuns();
    holdParts('aaaaa', 'bbbbb');
    await expect(make(runs).completeUpload({ ...complete } as any, { userId: USER })).resolves.toEqual({ msg: 1, value: 'Merge started...' });
    expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
    expect(runs.fileSent).toHaveBeenCalledTimes(1);
    expect(runs.fileSent).toHaveBeenCalledWith(UPID, sent);
  });

  it('a refused complete-upload (a part missing: 409) tells nothing; a repeat after it started does not tell it again', async () => {
    const runs = fakeRuns();
    const svc = make(runs);
    holdParts('aaaaa');
    await expect(svc.completeUpload({ ...complete } as any, { userId: USER })).rejects.toBeInstanceOf(ConflictException);
    expect(runs.fileSent).not.toHaveBeenCalled();
    holdParts('aaaaa', 'bbbbb');
    await expect(svc.completeUpload({ ...complete } as any, { userId: USER })).resolves.toEqual({ msg: 1, value: 'Merge started...' });
    await expect(svc.completeUpload({ ...complete } as any, { userId: USER })).resolves.toEqual({ msg: 1, value: 'Merge already started' });
    expect(runs.fileSent).toHaveBeenCalledTimes(1);
    expect(runs.fileSent).toHaveBeenCalledWith(UPID, sent);
  });

  it('a chunk of the batch keeps the run alive', async () => {
    const runs = fakeRuns();
    await expect(make(runs).saveChunk(arriving(3), { identifier: ID, chunkNumber: '3', nUPid: UPID }, { userId: USER })).resolves.toEqual({ m: 1, i: '3' });
    expect(fs.existsSync(path.join(CHUNKS, '3'))).toBe(true);
    expect(runs.touch).toHaveBeenCalledWith(UPID);
  });

  it('a refused chunk, or a request with no part, does not keep the run alive', async () => {
    const runs = fakeRuns();
    const svc = make(runs);
    // the part arriving is part 3, the request says 4
    await expect(svc.saveChunk(arriving(3), { identifier: ID, chunkNumber: '4', nUPid: UPID }, { userId: USER })).rejects.toBeInstanceOf(BadRequestException);
    await expect(svc.saveChunk(undefined as any, { identifier: ID, chunkNumber: '3', nUPid: UPID }, { userId: USER })).resolves.toEqual({ m: -1, i: '3' });
    expect(runs.touch).not.toHaveBeenCalled();
  });

  it('upload-job hands over the page totals of each batch', async () => {
    const runs = fakeRuns();
    await make(runs).uploadJob({ jUPids: [{ nUPid: UPID, nTotal: 3, nComplete: 2, nFailed: 1 }] } as any, { userId: USER });
    expect(runs.pageDone).toHaveBeenCalledWith(UPID, { nUPid: UPID, nTotal: 3, nComplete: 2, nFailed: 1 });
  });

  it('every route answers as before when every hook throws or rejects', async () => {
    const runs = brokenRuns();
    const svc = make(runs);
    holdParts('aaaaa', 'bbbbb');
    await expect(svc.setUploadStatus({ nUPid: UPID, nTotal: 4 } as any, { userId: USER })).resolves.toEqual({ msg: 1 });
    await expect(svc.completeUpload({ ...complete } as any, { userId: USER })).resolves.toEqual({ msg: 1, value: 'Merge started...' });
    await expect(svc.saveChunk(arriving(3), { identifier: ID, chunkNumber: '3', nUPid: UPID }, { userId: USER })).resolves.toEqual({ m: 1, i: '3' });
    await expect(svc.uploadJob({ jUPids: [{ nUPid: UPID, nTotal: 3, nComplete: 3, nFailed: 0 }] } as any, { userId: USER })).resolves.toEqual({ msg: 1 });
    expect(runs.batchStarted).toHaveBeenCalled();
    expect(runs.fileSent).toHaveBeenCalled();
    expect(runs.touch).toHaveBeenCalled();
    expect(runs.pageDone).toHaveBeenCalled();
    await new Promise(r => setImmediate(r));
  });

  it('works as before with no UploadRuns at all (older wiring, tests)', async () => {
    const svc = make(undefined);
    holdParts('aaaaa', 'bbbbb');
    await expect(svc.setUploadStatus({ nUPid: UPID, nTotal: 4 } as any, { userId: USER })).resolves.toEqual({ msg: 1 });
    await expect(svc.completeUpload({ ...complete } as any, { userId: USER })).resolves.toEqual({ msg: 1, value: 'Merge started...' });
    await expect(svc.saveChunk(arriving(3), { identifier: ID, chunkNumber: '3', nUPid: UPID }, { userId: USER })).resolves.toEqual({ m: 1, i: '3' });
  });

  it('a save job that failed its last attempt is a failed file; an attempt that will be retried is not', async () => {
    const runs = fakeRuns();
    const mergeQueue = queue();
    new ChunksUploadService(new UploadService(config as any), redis as any, logs as any, mergeQueue as any, queue() as any,
      queue() as any, queue() as any, config as any, { emit: jest.fn() } as any, {} as any, { rowQuery: jest.fn() } as any,
      { check: jest.fn() } as any, runs as any);
    const failed = mergeQueue.on.mock.calls.find(c => c[0] === 'failed')![1] as (job: unknown, err: Error) => void;
    const data = { nUPid: UPID, identifier: ID, cFilename: 'Statement.pdf', name: 'file_1', filetype: 'pdf' };
    failed({ data, attemptsMade: 1, opts: { attempts: 3 } }, new Error('disk'));
    expect(runs.fileFailed).not.toHaveBeenCalled();
    failed({ data, attemptsMade: 3, opts: { attempts: 3 } }, new Error('disk'));
    expect(runs.fileFailed).toHaveBeenCalledWith(UPID, ID, 'The file could not be saved.', { name: 'Statement.pdf' });
    expect(() => failed({ data: null, attemptsMade: 3, opts: { attempts: 3 } }, new Error('x'))).not.toThrow();
  });
});

describe('FileMergeProcessor tells UploadRuns when the parts of a file cannot be put together', () => {
  const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
  const make = (runs: unknown, queue = { add: jest.fn(async () => ({})) }) =>
    new FileMergeProcessor(new UploadService(config as any), {} as any, { emit: jest.fn() } as any, queue as any, config as any,
      logs as any, runs as any);
  const job = (over: Record<string, unknown> = {}) => ({
    data: { fileId: ID, nUPid: UPID, startChunk: 0, endChunk: 1, body: null, path: '../../outside.pdf', nMasterid: USER, ...over },
  });
  /** The one whole-file join complete-upload queues since Phase 1 (item 4): two parts, 10 bytes. */
  const strictJob = () => job({ path: DOC_PATH, strict: true, total: 2, expectedBytes: 10, body: { identifier: ID, nUPid: UPID } });

  inTempWorkingDirectory('upload-runs-join-');

  it('a part that cannot be put together is a failed file', async () => {
    const runs = fakeRuns();
    await make(runs).handleSequentialChunkMerge(job() as any);
    expect(runs.fileFailed).toHaveBeenCalledWith(UPID, ID, 'The parts of the file could not be put together.', {});
  });

  it('a whole-file join that finds a part missing is a failed file, and nothing goes on to be saved', async () => {
    const runs = fakeRuns();
    const queue = { add: jest.fn(async () => ({})) };
    holdParts('aaaaa');
    fs.mkdirSync(`assets/doc/case${CASE}`, { recursive: true });
    await make(runs, queue).handleSequentialChunkMerge(strictJob() as any);
    expect(runs.fileFailed).toHaveBeenCalledWith(UPID, ID, 'The parts of the file could not be put together.', {});
    expect(queue.add).not.toHaveBeenCalled();
  });

  it('a whole-file join that succeeds is not a failed file: it goes on to be saved', async () => {
    const runs = fakeRuns();
    const queue = { add: jest.fn(async () => ({})) };
    holdParts('aaaaa', 'bbbbb');
    fs.mkdirSync(`assets/doc/case${CASE}`, { recursive: true });
    await make(runs, queue).handleSequentialChunkMerge(strictJob() as any);
    expect(fs.readFileSync(`assets/${DOC_PATH}`, 'utf8')).toBe('aaaaabbbbb');
    expect(queue.add).toHaveBeenCalledTimes(1);
    expect(runs.fileFailed).not.toHaveBeenCalled();
  });

  it('a hook that throws changes nothing; no UploadRuns works as before', async () => {
    const broken = brokenRuns();
    await expect(make(broken).handleSequentialChunkMerge(job() as any)).resolves.toBeUndefined();
    expect(broken.fileFailed).toHaveBeenCalled();
    await expect(make(undefined).handleSequentialChunkMerge(job() as any)).resolves.toBeUndefined();
  });
});

describe('MergeProcessor tells UploadRuns how each file ended', () => {
  const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
  let home: string;
  let work: string;
  let fileInfo: any;
  let queues: Record<string, { add: jest.Mock }>;
  let filecopy: { storeReplacement: jest.Mock };

  const processor = (runs: unknown, over: Record<string, unknown> = {}) => {
    fileInfo = {
      updateFileInfo: jest.fn(async () => ({ msg: 1, nBundledetailid: DOC })),
      jobStart: jest.fn(async () => ({ msg: 1, nJobid: 'job-1' })),
      convertLog: jest.fn(),
      ...over,
    };
    queues = Object.fromEntries(['unzip', 'copy', 'snap', 'ocr', 'convert', 'email', 'delete'].map(k => [k, { add: jest.fn(async () => ({})) }]));
    // Safe Replace (Phase 1, P0-F1 / G7): a replacement is put in storage and checked before the document switches to it.
    filecopy = { storeReplacement: jest.fn(async () => true) };
    return new MergeProcessor(
      new UploadService(config as any), { verifyFile: jest.fn(async () => ({ isValidate: true, totalpages: 1, pagerotation: 0 })) } as any,
      { createDirectoryHierarchy: jest.fn(async () => true) } as any, config as any, fileInfo, { deleteList: jest.fn(), deleteChunks: jest.fn() } as any,
      logs as any, queues.unzip as any, { emit: jest.fn() } as any, queues.copy as any, queues.snap as any, queues.ocr as any,
      queues.convert as any, queues.email as any, queues.delete as any, filecopy as any, runs as any,
    );
  };
  const job = (data: Record<string, unknown> = {}) => ({
    data: { identifier: ID, nUPid: UPID, nCaseid: CASE, name: 'file_1', filetype: 'PDF', cFilename: 'Statement.pdf', filesize: 11, nUDid: UDID, ...data },
  }) as any;

  beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
    home = process.cwd();
  });
  afterAll(() => jest.restoreAllMocks());
  beforeEach(() => {
    jest.clearAllMocks();
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-runs-'));
    process.chdir(work);
    fs.mkdirSync(`assets/upload-chunks/${ID}`, { recursive: true });
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  it('a recorded document is a saved file', async () => {
    const runs = fakeRuns();
    await processor(runs).handleMerge(job());
    expect(runs.fileStored).toHaveBeenCalledWith(UPID, ID, 'Statement.pdf');
    expect(runs.fileFailed).not.toHaveBeenCalled();
  });

  it('a document the database refused is a failed file with the reason', async () => {
    const runs = fakeRuns();
    await processor(runs, { updateFileInfo: jest.fn(async () => ({ msg: -1, value: 'x' })) }).handleMerge(job());
    expect(runs.fileFailed).toHaveBeenCalledWith(UPID, ID, 'The document could not be saved.', { name: 'Statement.pdf' });
    expect(runs.fileStored).not.toHaveBeenCalled();
  });

  it('an unsafe name is a failed file', async () => {
    const runs = fakeRuns();
    await processor(runs).handleMerge(job({ name: '../../escaped' }));
    expect(runs.fileFailed).toHaveBeenCalledWith(UPID, ID, 'The file name or path is not safe.', { name: 'Statement.pdf' });
  });

  it('a ZIP waits to be unpacked; a ZIP that cannot be queued for unpacking is a failed file', async () => {
    const runs = fakeRuns();
    await processor(runs).handleMerge(job({ filetype: 'ZIP', cFilename: 'Evidence.zip' }));
    expect(runs.zipQueued).toHaveBeenCalledWith(UPID, ID, 'Evidence.zip');
    expect(runs.fileStored).not.toHaveBeenCalled();
    const refused = fakeRuns();
    await processor(refused, { jobStart: jest.fn(async () => ({ msg: -1 })) }).handleMerge(job({ filetype: 'ZIP', cFilename: 'Evidence.zip' }));
    expect(refused.fileFailed).toHaveBeenCalledWith(UPID, ID, 'The ZIP could not be prepared for unpacking.', { name: 'Evidence.zip' });
  });

  it('a replacement stored and checked first is a saved file', async () => {
    const runs = fakeRuns();
    await processor(runs).handleMerge(job({ nBundledetailid: DOC }));
    expect(filecopy.storeReplacement).toHaveBeenCalledTimes(1);
    expect(runs.fileStored).toHaveBeenCalledWith(UPID, ID, 'Statement.pdf');
    expect(runs.fileFailed).not.toHaveBeenCalled();
  });

  // FINDING (left failing on purpose, not fixed here): merge.processor.ts lines 237-241, Safe Replace's "could not be
  // stored" path (REPLACE-NOT-STORED), ends the file (FILE-INSERT-FAILED to the page, chunks removed, return) without
  // telling UploadRuns, so Admin > Processes keeps the file as sent and never counts it failed. The hooks were written
  // against the code before Safe Replace, which had no such path.
  it('a replacement that could not be stored is a failed file (the document is left as it was)', async () => {
    const runs = fakeRuns();
    const p = processor(runs);
    filecopy.storeReplacement.mockResolvedValue(false);
    await p.handleMerge(job({ nBundledetailid: DOC }));
    expect(fileInfo.updateFileInfo).not.toHaveBeenCalled();
    expect(runs.fileStored).not.toHaveBeenCalled();
    expect(runs.fileFailed).toHaveBeenCalledWith(UPID, ID, expect.any(String), { name: 'Statement.pdf' });
  });

  it('a hook that throws changes nothing: the document is still queued for storage', async () => {
    const runs = brokenRuns();
    await processor(runs).handleMerge(job());
    expect(runs.fileStored).toHaveBeenCalled();
    expect(queues.copy.add).toHaveBeenCalledTimes(1);
  });
});

describe('UnzipProcessor tells UploadRuns how the ZIP is unpacking', () => {
  let fileInfo: any;
  let job: any;
  let instances: ZipService[];

  const processor = (runs: unknown) => {
    instances = [];
    const detail = { nJobid: 'job-1', nCaseid: CASE, cPath: `doc/case${CASE}/file_1.zip`, nUserid: USER, identifier: ID, converttype: 'N' };
    fileInfo = {
      getJobDetail: jest.fn(async () => ({ ...detail })),
      saveBundle: jest.fn(async () => [{ nBundledetailid: DOC, path: 'Report.pdf', cSavepath: `doc/case${CASE}/dc_1.pdf` }]),
      finalUpdate: jest.fn(async () => ({ msg: 1 })), jobFailed: jest.fn(), validateZipExtraction: jest.fn().mockResolvedValue(true),
    };
    fileInfo.saveBundleWithCheckpoint = jest.fn(async (d: any, e: any[], checkpoint: any) => {
      const rows = await fileInfo.saveBundle(d, e);
      await checkpoint(rows);
      return rows;
    });
    const config = { get: (key: string) => (key === 'ASSETS' ? './assets/' : undefined) };
    const utility = { emit: jest.fn() };
    const mover = { MovingToS3: jest.fn().mockResolvedValue(true) };
    const moduleRef = { create: jest.fn(async () => {
      const zip = new ZipService(config as any, {} as any, fileInfo, utility as any, logs as any, {} as any, {} as any, {} as any, {} as any, mover as any);
      zip.zipFile = { close: jest.fn() };
      jest.spyOn(zip, 'openZipFile').mockResolvedValue(true);
      jest.spyOn(zip, 'readFiles').mockResolvedValue([{ path: 'Report.pdf', entry: {} }]);
      jest.spyOn(zip, 'formateData').mockImplementation(async () => {
        zip.result = [{ id: 'plan-id' }];
        return zip.result;
      });
      jest.spyOn(zip, 'movefiles').mockResolvedValue(true);
      instances.push(zip);
      return zip;
    }) };
    job = { data: { nJobid: 'job-1', nUPid: UPID, nUDid: UDID, identifier: ID }, opts: { attempts: 3 }, attemptsMade: 0,
      update: jest.fn(async (d: any) => { job.data = JSON.parse(JSON.stringify(d)); }) };
    return new UnzipProcessor(fileInfo, utility as any, moduleRef as any, logs as any, config as any, runs as any);
  };

  beforeEach(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(require('fs/promises'), 'unlink').mockResolvedValue(undefined);
  });
  afterEach(() => jest.restoreAllMocks());

  it('reports the unpacking progress and the end: every entry unpacked', async () => {
    const runs = fakeRuns();
    await processor(runs).handleUnzip(job);
    expect(runs.zipProgress).toHaveBeenCalledWith(UPID, ID, { total: 1, done: 0, failed: 0 });
    expect(runs.zipFinished).toHaveBeenCalledWith(UPID, ID, true, undefined, { total: 1, done: 1, failed: 0 });
  });

  it('a failed attempt that will be retried reports no end; the last failed attempt does, with the reason', async () => {
    const runs = fakeRuns();
    const p = processor(runs);
    // the archive cannot be opened
    (p as any).moduleRef.create.mockImplementation(async () => ({
      openZipFile: jest.fn(async () => false), failedTask: jest.fn(async () => true), zipFile: null, totalTasks: 0,
      recordFlush: jest.fn(), // upload records (off here): the real ZipService has it and never throws
    }));
    await expect(p.handleUnzip(job)).rejects.toThrow('ZIP archive could not be opened');
    expect(runs.zipFinished).not.toHaveBeenCalled();
    job.attemptsMade = 2;
    await expect(p.handleUnzip(job)).rejects.toThrow('ZIP archive could not be opened');
    expect(runs.zipFinished).toHaveBeenCalledWith(UPID, ID, false, 'The ZIP could not be opened.', undefined);
  });

  it('a hook that throws changes nothing: the ZIP still completes', async () => {
    await expect(processor(brokenRuns()).handleUnzip(job)).resolves.toBeUndefined();
    expect(fileInfo.finalUpdate).toHaveBeenCalledWith(expect.objectContaining({ cIsFinal: 'Y' }));
  });
});
