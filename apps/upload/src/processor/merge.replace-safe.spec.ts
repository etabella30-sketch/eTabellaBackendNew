import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { MergeProcessor } from './merge.processor';
import { UploadService } from '../upload.service';

// Safe Replace (upload redesign Phase 1, finding P0-F1, safeguard G7). Before: the document row was switched to the
// new file, the earlier file was queued for deletion at once (local copy AND the object in storage), and only then
// was the new file copied to storage — a failed copy left the document pointing at nothing, with the earlier file
// gone. Now, when a file replaces an existing document and its original is the stored file:
//   1. the new file is stored and its stored size checked BEFORE the row is switched;
//   2. if that fails, the row is not switched and nothing is queued: the existing document is unchanged;
//   3. the earlier file is never queued for deletion (kept as an earlier stored version, and logged);
//   4. the copy job is told the file is already stored, so it is not sent to storage a second time.

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const UPID = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const EXISTING = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const ID = 'file_123.PDF_2b8c7a9e-4f1d-4c3a-9d2e-7a6b5c4d3e2f';
const NEW_PATH = `doc/case${CASE}/file_123.PDF`;
const EARLIER = `doc/case${CASE}/file_099.PDF`;
const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn(), report: jest.fn() };
const utility = { emit: jest.fn() };

describe('MergeProcessor: a replacement is stored and checked before the document switches to it', () => {
    let home: string;
    let work: string;
    let fileInfo: { updateFileInfo: jest.Mock; jobStart: jest.Mock; convertLog: jest.Mock };
    let queues: Record<string, { add: jest.Mock }>;
    let filecopy: { storeReplacement: jest.Mock };

    beforeAll(() => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        home = process.cwd();
    });
    afterAll(() => jest.restoreAllMocks());
    beforeEach(() => {
        jest.clearAllMocks();
        work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-replace-'));
        process.chdir(work);
        fs.mkdirSync(`assets/upload-chunks/${ID}`, { recursive: true });
        fs.mkdirSync(`assets/doc/case${CASE}`, { recursive: true });
        fs.writeFileSync(`assets/${NEW_PATH}`, '%PDF-1.4 new');
    });
    afterEach(() => {
        process.chdir(home);
        fs.rmSync(work, { recursive: true, force: true });
    });

    const processor = () => {
        fileInfo = {
            updateFileInfo: jest.fn(async () => ({ msg: 1, nBundledetailid: EXISTING, cStatus: 'C', cOldpath: EARLIER })),
            jobStart: jest.fn(async () => ({ msg: -1 })),
            convertLog: jest.fn(),
        };
        queues = Object.fromEntries(['unzip', 'copy', 'snap', 'ocr', 'convert', 'email', 'delete'].map((k) => [k, { add: jest.fn(async () => ({})) }]));
        filecopy = { storeReplacement: jest.fn(async () => true) };
        return new MergeProcessor(
            new UploadService(config as any),
            { verifyFile: jest.fn(async () => ({ isValidate: true, totalpages: 1, pagerotation: 0 })) } as any,
            { createDirectoryHierarchy: jest.fn(async () => true) } as any,
            config as any, fileInfo as any, { deleteList: jest.fn(), deleteChunks: jest.fn() } as any, logs as any,
            queues.unzip as any, utility as any, queues.copy as any, queues.snap as any, queues.ocr as any,
            queues.convert as any, queues.email as any, queues.delete as any, filecopy as any,
        );
    };
    const job = (data: Record<string, unknown> = {}) => ({
        data: { identifier: ID, nUPid: UPID, nCaseid: CASE, name: 'file_123', filetype: 'PDF', filesize: 12, nUDid: null, nBundledetailid: EXISTING, ...data },
    }) as any;

    it('stores the new file and checks it before the row is switched', async () => {
        await processor().handleMerge(job());
        expect(filecopy.storeReplacement).toHaveBeenCalledWith(NEW_PATH);
        expect(filecopy.storeReplacement.mock.invocationCallOrder[0]).toBeLessThan(fileInfo.updateFileInfo.mock.invocationCallOrder[0]);
        expect(fileInfo.updateFileInfo).toHaveBeenCalledWith(expect.objectContaining({ nBundledetailid: EXISTING, cPath: NEW_PATH }));
    });

    it('when storing fails, the existing document is left as it was: no switch, nothing queued, failure reported', async () => {
        const p = processor();
        filecopy.storeReplacement.mockResolvedValue(false);
        await p.handleMerge(job());
        expect(fileInfo.updateFileInfo).not.toHaveBeenCalled();
        for (const q of Object.values(queues)) expect(q.add).not.toHaveBeenCalled();
        expect(utility.emit).toHaveBeenCalledWith(expect.objectContaining({ event: 'FILE-INSERT-FAILED', data: expect.objectContaining({ identifier: ID, reason: 'REPLACE-NOT-STORED' }) }));
        expect(utility.emit).not.toHaveBeenCalledWith(expect.objectContaining({ event: 'FILE-INSERT-COMPLETE' }));
    });

    it('when storing throws, it is treated as not stored', async () => {
        const p = processor();
        filecopy.storeReplacement.mockRejectedValue(new Error('storage unavailable'));
        await p.handleMerge(job());
        expect(fileInfo.updateFileInfo).not.toHaveBeenCalled();
        expect(utility.emit).toHaveBeenCalledWith(expect.objectContaining({ event: 'FILE-INSERT-FAILED' }));
    });

    it('never queues the earlier file for deletion; it is kept and logged', async () => {
        await processor().handleMerge(job());
        expect(queues.delete.add).not.toHaveBeenCalled();
        expect(logs.info).toHaveBeenCalledWith(expect.stringContaining(`kept earlier file ${EARLIER}`), expect.any(String));
    });

    it('tells the copy job the file is already stored, so it is not sent to storage twice', async () => {
        await processor().handleMerge(job());
        expect(queues.copy.add).toHaveBeenCalledWith(expect.objectContaining({ cPath: NEW_PATH, nBundledetailid: EXISTING, stored: true }), expect.anything());
        expect(utility.emit).toHaveBeenCalledWith(expect.objectContaining({ event: 'FILE-INSERT-COMPLETE' }));
    });

    it('a new document (nothing replaced) is unchanged: not stored early, copy job as before', async () => {
        const p = processor();
        fileInfo.updateFileInfo.mockResolvedValue({ msg: 1, nBundledetailid: EXISTING, cStatus: 'C', cOldpath: null });
        await p.handleMerge(job({ nBundledetailid: undefined }));
        expect(filecopy.storeReplacement).not.toHaveBeenCalled();
        expect(fileInfo.updateFileInfo).toHaveBeenCalled();
        const copied = queues.copy.add.mock.calls[0][0];
        expect(copied).toMatchObject({ cPath: NEW_PATH });
        expect(copied).not.toHaveProperty('stored');
    });

    it('a "convert only" replacement (original not stored) is not stored early, and the earlier file is still kept', async () => {
        fs.writeFileSync(`assets/doc/case${CASE}/file_123.docx`, 'docx');
        const p = processor();
        await p.handleMerge(job({ filetype: 'docx', bIsconvert: true, converttype: 'C' }));
        expect(filecopy.storeReplacement).not.toHaveBeenCalled();
        expect(queues.convert.add).toHaveBeenCalled();
        expect(queues.delete.add).not.toHaveBeenCalled();
    });
});
