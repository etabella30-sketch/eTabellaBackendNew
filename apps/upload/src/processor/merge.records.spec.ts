import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { MergeProcessor } from './merge.processor';
import { FileMergeProcessor } from './file.specify.merge.processor';
import { UploadService } from '../upload.service';

/**
 * Upload records 2026-12-17 (migrations 17a / 17b / 17d) in the final step of an upload (MergeProcessor) and in the join
 * (FileMergeProcessor), behind UPLOAD_RECORDS_ENABLED:
 *  - off (or no records service): the same calls, queues and events as before; no record;
 *  - on: a saved document is recorded ('uploaded', step 'saved') with its stored file (role 'document', size and SHA-256
 *    of the join); a replacement as 'replaced' (old path → new path); a ZIP accepted for unpacking as stored role 'zip';
 *    a file not saved as 'failed' with the reason;
 *  - on: a file cancelled or expired before its final step is not saved, not queued, and the page is told
 *    (FILE-INSERT-FAILED, reason CANCELLED / EXPIRED); its parts stay for the cleaner;
 *  - on: the join hands its size and SHA-256 to the final step; a cancelled file is not joined (passed on, so the batch
 *    count still closes).
 */

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const UPID = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const UD = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const USER = '11111111-1111-4111-8111-111111111111';
const DOC = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const ID = 'file_123.PDF_2b8c7a9e-4f1d-4c3a-9d2e-7a6b5c4d3e2f';
const NEW_PATH = `doc/case${CASE}/file_123.PDF`;
const EARLIER = `doc/case${CASE}/file_099.PDF`;
const SHA = 'b'.repeat(64);
const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn(), report: jest.fn() };
const utility = { emit: jest.fn() };

function fakeRecords(enabled: boolean, ended: 'X' | 'E' | null = null) {
  const jobs: Promise<unknown>[] = [];
  return {
    enabled,
    later: jest.fn((_what: string, work: () => Promise<unknown>) => { if (enabled) jobs.push(work()); }),
    audit: jest.fn(async (..._args: any[]) => true),
    stored: jest.fn(async (..._args: any[]) => true),
    endedStatus: jest.fn(async (..._args: any[]) => ended),
    afterSaved: jest.fn(async (..._args: any[]) => undefined),
    flush: async () => { await Promise.all(jobs); },
  };
}

describe('MergeProcessor: upload records', () => {
  let home: string;
  let work: string;
  let fileInfo: { updateFileInfo: jest.Mock; jobStart: jest.Mock; convertLog: jest.Mock };
  let queues: Record<string, { add: jest.Mock }>;
  let filecopy: { storeReplacement: jest.Mock };
  let rds: { deleteList: jest.Mock; deleteChunks: jest.Mock };

  beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
    home = process.cwd();
  });
  afterAll(() => jest.restoreAllMocks());
  beforeEach(() => {
    jest.clearAllMocks();
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-merge-records-'));
    process.chdir(work);
    fs.mkdirSync(`assets/upload-chunks/${ID}`, { recursive: true });
    fs.mkdirSync(`assets/doc/case${CASE}`, { recursive: true });
    fs.writeFileSync(`assets/${NEW_PATH}`, '%PDF-1.4 new');
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  const processor = (records?: ReturnType<typeof fakeRecords>, saved: any = { msg: 1, nBundledetailid: DOC, cStatus: 'C' }) => {
    fileInfo = {
      updateFileInfo: jest.fn(async () => saved),
      jobStart: jest.fn(async () => ({ msg: 1, nJobid: 'job-1' })),
      convertLog: jest.fn(),
    };
    queues = Object.fromEntries(['unzip', 'copy', 'snap', 'ocr', 'convert', 'email', 'delete'].map((k) => [k, { add: jest.fn(async () => ({})) }]));
    filecopy = { storeReplacement: jest.fn(async () => true) };
    rds = { deleteList: jest.fn(), deleteChunks: jest.fn() };
    return new MergeProcessor(
      new UploadService(config as any),
      { verifyFile: jest.fn(async () => ({ isValidate: true, totalpages: 1, pagerotation: 0 })) } as any,
      { createDirectoryHierarchy: jest.fn(async () => true) } as any,
      config as any, fileInfo as any, rds as any, logs as any,
      queues.unzip as any, utility as any, queues.copy as any, queues.snap as any, queues.ocr as any,
      queues.convert as any, queues.email as any, queues.delete as any, filecopy as any,
      undefined /* Admin > Processes runs */, ...(records ? [records as any] : []),
    );
  };
  const job = (data: Record<string, unknown> = {}) => ({
    data: {
      identifier: ID, nUPid: UPID, nCaseid: CASE, name: 'file_123', filetype: 'PDF', filesize: 12, nUDid: UD,
      nBundledetailid: null, nMasterid: USER, cFilename: 'Exhibit.pdf', ...data,
    },
  }) as any;

  describe('switch off', () => {
    for (const [label, make] of [['no records service', () => undefined], ['records off', () => fakeRecords(false)]] as const) {
      it(`${label}: a saved document goes on exactly as before and nothing is recorded`, async () => {
        const records = make();
        const p = processor(records as any);
        await p.handleMerge(job({ joined: undefined }));
        expect(fileInfo.updateFileInfo).toHaveBeenCalledTimes(1);
        expect(queues.copy.add).toHaveBeenCalledWith({ cPath: NEW_PATH, converttype: undefined, nBundledetailid: DOC, nUPid: UPID }, expect.any(Object));
        expect(utility.emit).toHaveBeenCalledWith(expect.objectContaining({ event: 'FILE-INSERT-COMPLETE' }));
        expect(rds.deleteChunks).toHaveBeenCalled();
        if (records) {
          expect(records.endedStatus).not.toHaveBeenCalled();
          expect(records.later).not.toHaveBeenCalled();
        }
      });
    }
  });

  describe('switch on', () => {
    it('a saved document: audit "uploaded / saved" and its stored file with the join\'s size and SHA-256', async () => {
      const records = fakeRecords(true);
      await processor(records).handleMerge(job({ joined: { bytes: 12, sha256: SHA } }));
      await records.flush();
      expect(records.audit).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UPID },
        [{ cAction: 'uploaded', nUDid: UD, nBundledetailid: DOC, jDetails: { step: 'saved', cPath: NEW_PATH, cName: 'Exhibit.pdf', cStatus: 'C' } }],
        { nMasterid: USER, cSource: 'upload-app' });
      expect(records.stored).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UPID },
        [{ nUDid: UD, nBundledetailid: DOC, cRole: 'document', cPath: NEW_PATH, nBytes: 12, cSha256: SHA }]);
      expect(records.afterSaved).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UPID, nUDid: UD, nBundledetailid: DOC, nMasterid: USER, cPath: NEW_PATH });
    });

    it('without the join\'s checksum (a job queued by an earlier server) the document is audited, no stored-file record', async () => {
      const records = fakeRecords(true);
      await processor(records).handleMerge(job());
      await records.flush();
      expect(records.audit).toHaveBeenCalled();
      expect(records.stored).not.toHaveBeenCalled();
    });

    it('a replacement: audit "replaced" with the earlier and the new path', async () => {
      const records = fakeRecords(true);
      await processor(records, { msg: 1, nBundledetailid: DOC, cStatus: 'C', cOldpath: EARLIER })
        .handleMerge(job({ nBundledetailid: DOC, joined: { bytes: 12, sha256: SHA } }));
      await records.flush();
      expect(records.audit).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UPID },
        [{ cAction: 'replaced', nUDid: UD, nBundledetailid: DOC, jDetails: { step: 'saved', cOldPath: EARLIER, cNewPath: NEW_PATH, cName: 'Exhibit.pdf', cStatus: 'C' } }],
        { nMasterid: USER, cSource: 'upload-app' });
    });

    it('a file not saved: audit "failed" with the reason; a replacement not stored: "failed" too', async () => {
      const records = fakeRecords(true);
      await processor(records, { msg: -1, value: 'Folder not found' }).handleMerge(job({ joined: { bytes: 12, sha256: SHA } }));
      await records.flush();
      expect(records.audit).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UPID },
        [{ cAction: 'failed', nUDid: UD, nBundledetailid: null, jDetails: { step: 'save', cReason: 'Folder not found', cName: 'Exhibit.pdf' } }],
        { nMasterid: USER, cSource: 'upload-app' });
      expect(records.stored).not.toHaveBeenCalled();

      const again = fakeRecords(true);
      const p = processor(again);
      filecopy.storeReplacement.mockResolvedValue(false);
      await p.handleMerge(job({ nBundledetailid: DOC }));
      await again.flush();
      expect(again.audit).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UPID },
        [{ cAction: 'failed', nUDid: UD, nBundledetailid: DOC, jDetails: { step: 'replace', cReason: 'The replacement could not be stored; the document was left unchanged.', cName: 'Exhibit.pdf' } }],
        { nMasterid: USER, cSource: 'upload-app' });
    });

    it('a ZIP accepted for unpacking: stored file role "zip" (no document)', async () => {
      const records = fakeRecords(true);
      fs.writeFileSync(`assets/doc/case${CASE}/file_123.ZIP`, 'PK');
      await processor(records).handleMerge(job({ filetype: 'ZIP', joined: { bytes: 2, sha256: SHA } }));
      await records.flush();
      expect(queues.unzip.add).toHaveBeenCalled();
      expect(records.stored).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UPID },
        [{ nUDid: UD, cRole: 'zip', cPath: `doc/case${CASE}/file_123.ZIP`, nBytes: 2, cSha256: SHA }]);
      expect(records.audit).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UPID },
        [{ cAction: 'uploaded', nUDid: UD, jDetails: { step: 'unpack_queued', nJobid: 'job-1', cName: 'Exhibit.pdf' } }],
        { nMasterid: USER, cSource: 'upload-app' });
    });

    it('a cancelled or expired file is not saved or queued; the page is told; its parts are left for the cleaner', async () => {
      for (const [ended, reason] of [['X', 'CANCELLED'], ['E', 'EXPIRED']] as const) {
        jest.clearAllMocks();
        const records = fakeRecords(true, ended);
        const p = processor(records);
        await p.handleMerge(job({ joined: { bytes: 12, sha256: SHA } }));
        expect(records.endedStatus).toHaveBeenCalledWith(UD);
        expect(fileInfo.updateFileInfo).not.toHaveBeenCalled();
        expect(fileInfo.jobStart).not.toHaveBeenCalled();
        for (const q of Object.values(queues)) expect(q.add).not.toHaveBeenCalled();
        expect(rds.deleteChunks).not.toHaveBeenCalled();
        expect(utility.emit).toHaveBeenCalledWith({ event: 'FILE-INSERT-FAILED', data: { identifier: ID, nMasterid: USER, msg: -1, reason } });
      }
    });
  });
});

describe('FileMergeProcessor: upload records', () => {
  const setup = (records?: ReturnType<typeof fakeRecords>) => {
    const mergeQueue = { add: jest.fn(async () => ({})) };
    const p = new FileMergeProcessor({} as any, {} as any, utility as any, mergeQueue as any, config as any, logs as any,
      undefined /* Admin > Processes runs */, ...(records ? [records as any] : []));
    const joinWhole = jest.spyOn(p, 'joinWhole').mockResolvedValue({ bytes: 12, sha256: SHA });
    return { p, mergeQueue, joinWhole };
  };
  const job = () => ({ data: { fileId: ID, nUPid: UPID, startChunk: 0, endChunk: 2, total: 3, strict: true, expectedBytes: 12, path: NEW_PATH, body: { identifier: ID, nUDid: UD, nCaseid: CASE } } }) as any;

  it('off (or absent): the body is passed on unchanged', async () => {
    for (const records of [undefined, fakeRecords(false)]) {
      const { p, mergeQueue, joinWhole } = setup(records);
      await p.handleSequentialChunkMerge(job());
      expect(joinWhole).toHaveBeenCalled();
      expect(mergeQueue.add).toHaveBeenCalledWith({ identifier: ID, nUDid: UD, nCaseid: CASE }, expect.any(Object));
    }
  });

  it('on: the join\'s size and SHA-256 ride with the body', async () => {
    const { p, mergeQueue } = setup(fakeRecords(true));
    await p.handleSequentialChunkMerge(job());
    expect(mergeQueue.add).toHaveBeenCalledWith({ identifier: ID, nUDid: UD, nCaseid: CASE, joined: { bytes: 12, sha256: SHA } }, expect.any(Object));
  });

  it('on: a cancelled file is not joined, and is passed on so the final step closes it', async () => {
    const { p, mergeQueue, joinWhole } = setup(fakeRecords(true, 'X'));
    await p.handleSequentialChunkMerge(job());
    expect(joinWhole).not.toHaveBeenCalled();
    expect(mergeQueue.add).toHaveBeenCalledWith({ identifier: ID, nUDid: UD, nCaseid: CASE }, expect.any(Object));
  });
});
