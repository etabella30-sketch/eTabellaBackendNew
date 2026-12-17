import 'reflect-metadata';
import { ArgumentMetadata, ValidationPipe } from '@nestjs/common';
import { MergeChunksReq } from '../../interfaces/chunk.interface';
import { UpdatefileinfoService } from '../updatefileinfo/updatefileinfo.service';
import { ZipRecords } from '../upload-records/zip-records';
import { zipDuplicates, zipDuplicatesField } from './zip-duplicates';

/*
 * ZIP files with the name of a document already in that folder (owner: "Fix ZIP bugs", decision "Follow the setting",
 * 2026-12-17). Before, such a file was written over the existing document's stored file. Now the upload's
 * "If a file already exists" setting rides in the unpacking job as cDuplicates: 'skip' leaves the file out; anything
 * else keeps it beside the existing document (et_upload_unzip_extractation 2026-12-17e marks rows 'skipped' / 'kept').
 */

describe('zipDuplicates: the allow-list', () => {
    it("only the exact string 'skip' skips", () => {
        expect(zipDuplicates('skip')).toBe('skip');
        for (const v of [undefined, null, '', 'keep', 'replace', 'ask', 'SKIP', ' skip', 1, {}, ['skip']]) {
            expect(zipDuplicates(v)).toBe('keep');
        }
    });

    it('a queued job carries cDuplicates only for skip (keep adds nothing: the job of before)', () => {
        expect(zipDuplicatesField('skip')).toEqual({ cDuplicates: 'skip' });
        expect(zipDuplicatesField('keep')).toEqual({});
        expect(zipDuplicatesField(undefined)).toEqual({});
        expect(zipDuplicatesField('replace')).toEqual({});
    });
});

describe('complete-upload body (MergeChunksReq) with cDuplicates, through the ValidationPipe of main.ts', () => {
    const pipe = new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true });
    const meta: ArgumentMetadata = { type: 'body', metatype: MergeChunksReq, data: '' };
    const body = (over: Record<string, unknown> = {}) => ({
        identifier: 'box.zip_7b1c2d3e-4f5a-4b6c-8d7e-9f0a1b2c3d4e', name: 'box', filetype: 'zip', cFilename: 'box.zip',
        totalChunks: 1, filesize: 10, nCaseid: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        nMasterid: '11111111-1111-4111-8111-111111111111', ...over,
    });

    it("accepts cDuplicates 'skip' and keeps it", async () => {
        const out: MergeChunksReq = await pipe.transform(body({ cDuplicates: 'skip' }), meta);
        expect(out.cDuplicates).toBe('skip');
    });

    it('a body without cDuplicates (the page of before) is accepted as before', async () => {
        const out: MergeChunksReq = await pipe.transform(body(), meta);
        expect(out.cDuplicates).toBeUndefined();
    });

    it.each([['keep'], ['replace'], ['SKIP'], [7], [{ a: 1 }]])('cDuplicates %p is not refused and becomes keep', async (v) => {
        const out: MergeChunksReq = await pipe.transform(body({ cDuplicates: v }), meta);
        expect(out.cDuplicates).toBe('keep');
    });
});

describe('ZIP checkpoint with skipped rows (UpdatefileinfoService)', () => {
    const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const OWNER = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
    const SECTION = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
    const DOC = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
    const detail: any = { nJobid: 'job-id', nUDid: 'detail-id', nUPid: 'upload-id', nCaseid: CASE, nUserid: OWNER,
        nSectionid: SECTION, nBundleid: null, cPath: `doc/case${CASE}/file_1.zip`, identifier: 'zip-1' };
    const saved = { nBundledetailid: DOC, nParentbundleid: null, cSavepath: `doc/case${CASE}/dc_${'a'.repeat(32)}.pdf`, path: 'a.pdf', cDuplicate: null };
    const skipped = { nBundledetailid: null, nParentbundleid: null, cSavepath: null, path: 'same.pdf', cDuplicate: 'skipped' };
    const db = (rows: any[]) => ({
        executeRef: jest.fn(async () => ({ success: true, data: [rows] })),
        saveAtomically: jest.fn(async (work: any) => work()),
    });

    it('accepts a skipped row without a document, and sends cDuplicates to the procedure', async () => {
        const d = db([saved, skipped]);
        const rows = await new UpdatefileinfoService(d as any).saveBundleWithCheckpoint({ ...detail, cDuplicates: 'skip' }, [], async () => undefined);
        expect(rows).toEqual([saved, skipped]);
        expect((d.executeRef.mock.calls[0] as any[])[1]).toMatchObject({ cDuplicates: 'skip' });
    });

    it('accepts a ZIP whose every file was skipped', async () => {
        await expect(new UpdatefileinfoService(db([skipped]) as any).saveBundleWithCheckpoint(detail, [], async () => undefined))
            .resolves.toEqual([skipped]);
    });

    it('still refuses a saved row without a document (the old bug 1) and a skipped row that carries one', async () => {
        await expect(new UpdatefileinfoService(db([{ ...saved, nBundledetailid: null }]) as any)
            .saveBundleWithCheckpoint(detail, [], async () => undefined)).rejects.toThrow('could not be saved');
        await expect(new UpdatefileinfoService(db([saved, { ...skipped, nBundledetailid: DOC + 'x', cSavepath: 'p' }]) as any)
            .saveBundleWithCheckpoint(detail, [], async () => undefined)).rejects.toThrow('could not be saved');
    });

    it('a cached snapshot is checked on its saved rows only; skipped rows are not looked up', async () => {
        const rowQuery = jest.fn()
            .mockResolvedValueOnce({ success: true, data: [{ nJobid: detail.nJobid }] })
            .mockResolvedValueOnce({ success: true, data: [{ nBundledetailid: DOC, nCreateId: OWNER, nSectionid: SECTION,
                nBundleid: null, cPath: saved.cSavepath, cStatus: 'P', nCaseid: CASE }] });
        await expect(new UpdatefileinfoService({ rowQuery } as any).validateZipExtraction(detail, [saved, skipped])).resolves.toBe(true);
        expect(rowQuery.mock.calls[1][1]).toEqual([[DOC]]);
    });

    it('a cached snapshot of only skipped rows: nothing to reuse, the procedure runs again (it skips them again)', async () => {
        const rowQuery = jest.fn().mockResolvedValueOnce({ success: true, data: [{ nJobid: detail.nJobid }] });
        await expect(new UpdatefileinfoService({ rowQuery } as any).validateZipExtraction(detail, [skipped])).resolves.toBe(false);
        expect(rowQuery).toHaveBeenCalledTimes(1);
    });
});

describe('ZipRecords: skipped and kept files are recorded', () => {
    const CASE = '22222222-2222-4222-8222-222222222222';
    const UP = '44444444-4444-4444-8444-444444444444';
    const ZIP = '77777777-7777-4777-8777-777777777777';

    function fakeRecords() {
        const jobs: Promise<unknown>[] = [];
        const records = {
            enabled: true,
            later: jest.fn((_w: string, work: () => Promise<unknown>) => { jobs.push(Promise.resolve().then(work).catch(() => undefined)); }),
            stored: jest.fn(async () => true),
            audit: jest.fn(async () => true),
            afterSaved: jest.fn(async () => undefined),
        };
        return { records, settle: () => Promise.all(jobs) };
    }

    it('each skipped file is audited as skipped with code exists; the outcome counts it apart from the saved ones', async () => {
        const { records, settle } = fakeRecords();
        const zip = new ZipRecords(records as any, { nCaseid: CASE, nUPid: UP, nUDid: ZIP, nUserid: 'owner' });
        zip.finish({ rejected: [], failures: [], skipped: [{ path: 'Tab 1/same.pdf' }],
            progress: () => ({ total: 3, completed: 3, failed: 0, pending: 0 }) } as any);
        await settle();
        const events = records.audit.mock.calls.flatMap((c: any[]) => c[1]);
        expect(events).toContainEqual(expect.objectContaining({ cAction: 'skipped',
            jDetails: expect.objectContaining({ step: 'zip_entry', cEntryPath: 'Tab 1/same.pdf', code: 'exists' }) }));
        expect(events).toContainEqual(expect.objectContaining({ cAction: 'uploaded',
            jDetails: expect.objectContaining({ step: 'unpacked', nTotal: 3, nSaved: 2, nSkipped: 1, nFailed: 0 }) }));
    });

    it('a file kept beside a same-named document says so in its saved record', async () => {
        const { records, settle } = fakeRecords();
        const zip = new ZipRecords(records as any, { nCaseid: CASE, nUPid: UP, nUDid: ZIP, nUserid: 'owner' });
        zip.entrySaved({ nBundledetailid: 'doc-1', path: 'same.pdf', cDuplicate: 'kept' }, `doc/case${CASE}/dc_1.pdf`, 'N');
        zip.flush();
        await settle();
        const events = records.audit.mock.calls.flatMap((c: any[]) => c[1]);
        expect(events[0]).toMatchObject({ cAction: 'uploaded', jDetails: { step: 'saved', cDuplicate: 'kept' } });
    });
});
