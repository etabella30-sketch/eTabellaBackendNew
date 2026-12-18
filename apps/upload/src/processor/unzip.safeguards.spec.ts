import * as crypto from 'crypto';
import * as fs from 'fs';
import * as path from 'path';
import { UnzipProcessor } from './unzip.processor';
import { ZipService } from '../services/zip/zip.service';
import { buildZip, FixtureEntry, makeAssets, removeAssets } from '../services/zip/zip-fixture-spec';

// The unzip job with the ZIP safeguards (PLAN section 8, D6): real ZIP files on disk, the real
// ZipService; the database, storage and the socket are stand-ins.

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ZIP_PATH = `doc/case${CASE}/file_1.zip`;

describe('Unzip job with the ZIP safeguards', () => {
    let assets: string;
    let env: Record<string, string>;
    let processor: UnzipProcessor;
    let fileInfo: any;
    let utility: { emit: jest.Mock };
    let mover: { MovingToS3: jest.Mock };
    let logs: any;
    let zip: ZipService;
    let job: any;
    let afterRead: ((zip: ZipService) => void) | null;

    const events = () => utility.emit.mock.calls.map(call => call[0]);
    const event = (name: string) => events().filter(e => e.event === name);
    const archive = () => path.join(assets, ZIP_PATH);
    const random = (n: number) => crypto.randomBytes(n);

    function writeZip(entries: FixtureEntry[]) {
        fs.writeFileSync(archive(), buildZip(entries));
    }

    beforeEach(() => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        assets = makeAssets(CASE);
        env = {};
        afterRead = null;
        const detail = { nJobid: 'job-1', nCaseid: CASE, cPath: ZIP_PATH, nUserid: 'owner', identifier: 'zip-1', converttype: 'N' };
        fileInfo = {
            getJobDetail: jest.fn(async () => ({ ...detail })),
            // what et_upload_unzip_extractation returns: one row per file of the folder plan
            saveBundle: jest.fn(async (_detail: any, plan: any[]) => plan.filter(p => !p.isFolder).map((p, i) => ({
                nBundledetailid: `doc-${i + 1}`, path: p.path, name: p.name,
                cSavepath: `doc/case${CASE}/dc_${i + 1}.${String(p.name).split('.').pop().toLowerCase()}`,
            }))),
            finalUpdate: jest.fn(async () => ({ msg: 1 })),
            jobFailed: jest.fn(async () => ({ msg: 1 })),
            validateZipExtraction: jest.fn().mockResolvedValue(true),
        };
        fileInfo.saveBundleWithCheckpoint = jest.fn(async (d: any, plan: any[], checkpoint: any) => {
            const rows = await fileInfo.saveBundle(d, plan);
            await checkpoint(rows);
            return rows;
        });
        const config = { get: (key: string) => (key === 'ASSETS' ? assets : env[key]) };
        logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
        utility = { emit: jest.fn() };
        mover = { MovingToS3: jest.fn().mockResolvedValue(true) };
        const moduleRef = { create: jest.fn(async () => {
            zip = new ZipService(config as any, {} as any, fileInfo, utility as any, logs,
                {} as any, {} as any, {} as any, {} as any, mover as any);
            const readFiles = zip.readFiles.bind(zip);
            jest.spyOn(zip, 'readFiles').mockImplementation(async (...args: any[]) => {
                const files = await readFiles(...args);
                afterRead?.(zip);
                return files;
            });
            return zip;
        }) };
        processor = new UnzipProcessor(fileInfo, utility as any, moduleRef as any, logs, config as any);
        job = { data: { nJobid: 'job-1', nUPid: 'upload-1', nUDid: 'detail-1', identifier: 'zip-1' },
            opts: { attempts: 3 }, attemptsMade: 0,
            update: jest.fn(async (data: any) => { job.data = JSON.parse(JSON.stringify(data)); }) };
    });

    afterEach(() => {
        try { zip?.zipFile?.close(); } catch (_) { /* closed */ }
        zip?.clearLogAction();
        removeAssets(assets);
        jest.restoreAllMocks();
    });

    it('a ZIP with too many entries stops before anything is saved, with the reason, and is not tried again', async () => {
        env.ZIP_MAX_ENTRIES = '2';
        writeZip([{ name: 'a.pdf', data: 'a' }, { name: 'b.pdf', data: 'b' }, { name: 'c.pdf', data: 'c' }]);
        await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
        expect(fileInfo.saveBundle).not.toHaveBeenCalled();
        expect(mover.MovingToS3).not.toHaveBeenCalled();
        expect(fileInfo.jobFailed).toHaveBeenCalledWith('job-1');
        expect(event('ZIP-FAILED')).toEqual([{ event: 'ZIP-FAILED', data: expect.objectContaining({
            identifier: 'zip-1', nJobid: 'job-1', nMasterid: 'owner', code: 'ZIP_TOO_MANY_ENTRIES',
            message: expect.stringMatching(/3 entries.*limit is 2.*Nothing was unpacked/), saved: 0,
        }) }]);
        expect(event('ZIP-COMPLETE')).toEqual([]);
        expect(logs.error).toHaveBeenCalledWith(expect.stringMatching(/ZIP_TOO_MANY_ENTRIES/), 'upload/upload-1/zip-1');
        expect(fs.existsSync(archive())).toBe(true);
    });

    it('a ZIP that unpacks past the total limit stops mid-way; saved documents stay and are counted in the reason', async () => {
        writeZip(Array.from({ length: 8 }, (_, i) => ({ name: `e${i}.txt`, data: Buffer.alloc(4096, 65 + i), method: 0 })));
        afterRead = (z) => { z.limits.maxTotalBytes = 10_000; }; // enforced on the bytes written, whatever the header says
        await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
        expect(mover.MovingToS3).toHaveBeenCalledTimes(2);
        const saved = mover.MovingToS3.mock.calls.map(call => call[2].nBundledetailid).sort();
        // the saved documents get their final details; the job is marked failed, not complete
        const sent = fileInfo.finalUpdate.mock.calls.flatMap((call: any[]) => JSON.parse(call[0].jFiles).map((f: any) => f.nBundledetailid)).sort();
        expect(sent).toEqual(saved);
        expect(fileInfo.finalUpdate.mock.calls.every((call: any[]) => call[0].cIsFinal === 'N')).toBe(true);
        expect(fileInfo.jobFailed).toHaveBeenCalledWith('job-1');
        expect(event('ZIP-FAILED')).toEqual([{ event: 'ZIP-FAILED', data: expect.objectContaining({
            code: 'ZIP_TOO_LARGE', saved: 2, notUnpacked: 6,
            message: expect.stringMatching(/Unpacking stopped.*2 files were saved.*6 were not unpacked/),
        }) }]);
        expect(event('ZIP-COMPLETE')).toEqual([]);
        expect(fs.existsSync(archive())).toBe(true);
    });

    it('failed entries do not fail the ZIP: the rest is saved, the job completes and the report lists each reason', async () => {
        const ok = random(600);
        writeZip([
            { name: 'ok.pdf', data: ok },
            { name: 'secret.pdf', data: random(100), encrypted: true, method: 0 },
            { name: '../escape.pdf', data: 'x' },
            { name: 'damaged.txt', data: 'damaged text '.repeat(20), crc: 7 },
        ]);
        await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
        expect(fileInfo.saveBundle.mock.calls[0][1].map((p: any) => p.path)).toEqual(['ok.pdf', 'damaged.txt']);
        expect(mover.MovingToS3).toHaveBeenCalledTimes(1);
        expect(fileInfo.jobFailed).not.toHaveBeenCalled();
        const final = fileInfo.finalUpdate.mock.calls.find((call: any[]) => call[0].cIsFinal === 'Y')[0];
        expect(JSON.parse(final.jFiles).map((f: any) => f.nBundledetailid)).toEqual(['doc-1']);
        const names = events().map(e => e.event);
        expect(names.lastIndexOf('ZIP-REPORT')).toBeLessThan(names.indexOf('ZIP-COMPLETE'));
        expect(event('ZIP-REPORT').pop().data).toMatchObject({ totalTasks: 4, completedTasks: 1, failedTasks: 3, pendingTasks: 0,
            failures: [
                { path: 'secret.pdf', code: 'ENTRY_ENCRYPTED', message: expect.any(String) },
                { path: '../escape.pdf', code: 'ENTRY_UNSAFE_PATH', message: expect.any(String) },
                { path: 'damaged.txt', code: 'ENTRY_CORRUPTED', message: expect.any(String) },
            ] });
        expect(event('ZIP-FAILED')).toEqual([]);
        expect(logs.error).toHaveBeenCalledWith(expect.stringMatching(/secret\.pdf.*password-protected/), 'upload/upload-1/zip-1');
        expect(fs.existsSync(archive())).toBe(false); // finished: removed as after any completed ZIP
    });

    it('a retry after a storage failure does not try a damaged entry again', async () => {
        writeZip([{ name: 'damaged.txt', data: 'damaged text '.repeat(20), crc: 7 }, { name: 'ok.pdf', data: random(300) }]);
        mover.MovingToS3.mockRejectedValueOnce(new Error('storage unavailable'));
        await expect(processor.handleUnzip(job)).rejects.toThrow('storage unavailable');
        expect(job.data.zipExtraction.items.find((i: any) => i.path === 'damaged.txt')._zipFailed).toMatchObject({ code: 'ENTRY_CORRUPTED' });
        job.attemptsMade = 1;
        utility.emit.mockClear();
        await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
        expect(fileInfo.saveBundle).toHaveBeenCalledTimes(1);
        expect(mover.MovingToS3.mock.calls.map(call => call[2].path)).toEqual(['ok.pdf', 'ok.pdf']);
        expect(event('ZIP-REPORT').pop().data).toMatchObject({ completedTasks: 1, failedTasks: 1 });
        expect(event('ZIP-COMPLETE')).toHaveLength(1);
    });

    it('a ZIP stopped at a limit also ends its Admin > Processes run as failed, with the same words', async () => {
        const runs = { zipProgress: jest.fn(async () => undefined), zipFinished: jest.fn(async () => undefined) };
        const built = processor as any;
        processor = new UnzipProcessor(built.fileInfo, built.utility, built.moduleRef, built.logService, built.config, runs as any);
        env.ZIP_MAX_ENTRIES = '2';
        writeZip([{ name: 'a.pdf', data: 'a' }, { name: 'b.pdf', data: 'b' }, { name: 'c.pdf', data: 'c' }]);
        await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
        expect(runs.zipFinished).toHaveBeenCalledTimes(1);
        expect(runs.zipFinished).toHaveBeenCalledWith('upload-1', 'zip-1', false,
            expect.stringMatching(/3 entries.*limit is 2.*Nothing was unpacked/), expect.anything());
    });

    it('a ZIP where every entry is refused stops with the reason instead of being tried three times', async () => {
        writeZip([{ name: '../a.pdf', data: 'a' }, { name: 'b.pdf', data: 'b', encrypted: true, method: 0 }]);
        await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
        expect(fileInfo.saveBundle).not.toHaveBeenCalled();
        expect(fileInfo.jobFailed).toHaveBeenCalledWith('job-1');
        expect(event('ZIP-FAILED')).toEqual([{ event: 'ZIP-FAILED', data: expect.objectContaining({
            code: 'ZIP_NOTHING_TO_UNPACK', failed: 2,
            failures: [expect.objectContaining({ code: 'ENTRY_UNSAFE_PATH' }), expect.objectContaining({ code: 'ENTRY_ENCRYPTED' })],
        }) }]);
    });

    it('when the stop itself cannot be saved, the job is handed back to Bull to try again', async () => {
        env.ZIP_MAX_ENTRIES = '1';
        writeZip([{ name: 'a.pdf', data: 'a' }, { name: 'b.pdf', data: 'b' }]);
        fileInfo.jobFailed.mockResolvedValueOnce({ msg: -1 });
        await expect(processor.handleUnzip(job)).rejects.toThrow(/could not be saved/);
        expect(event('ZIP-FAILED')).toEqual([]);
    });
});
