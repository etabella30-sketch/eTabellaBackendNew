import { OCR_HANDOFF_OPTIONS, OcrHandoffService, isUploadOcrJob, uploadOcrJob } from './ocr-handoff';

// OCR plan item 2f (qa-reports/ocr-cpu-2026-12-16): "Make text searchable (OCR)" on the upload page starts a run of
// the 3.0 OCR worker (et_ocr3_start, the procedure the Documents screen's "OCR..." uses) once the file is in storage.
// The old Redis lists are read by nothing since the 2.0 OCR app was removed (2026-12-16).

const CASE = '44444444-4444-4444-8444-444444444444';
const DOC = '11111111-1111-4111-8111-111111111111';
const USER = '33333333-3333-4333-8333-333333333333';
const DETAIL = '77777777-7777-4777-8777-777777777777';
const RUN = '99999999-9999-4999-8999-999999999999';

function fixture(answer: unknown = { success: true, data: [[{ msg: 1, value: 'OCR started.', nProcessid: RUN, nTotal: 1, nBusy: 0 }]] }) {
    const db = { executeRef: jest.fn().mockResolvedValue(answer) };
    const utility = { emit: jest.fn() };
    const log = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
    const service = new OcrHandoffService(db as any, utility as any, log as any);
    return { db, utility, log, service };
}

const job = (over: Record<string, unknown> = {}) =>
    uploadOcrJob({ nCaseid: CASE, nBundledetailid: DOC, nMasterid: USER, identifier: 'file.pdf_abc', nUDid: DETAIL, nUPid: 'up-1', ...over });

describe('uploadOcrJob', () => {
    it('marks the job as coming from an upload and keeps only what the start needs', () => {
        expect(job()).toEqual({
            cSource: 'upload', nBundledetailid: DOC,
            data: { nCaseid: CASE, nMasterid: USER, identifier: 'file.pdf_abc', nUDid: DETAIL, nUPid: 'up-1' },
        });
        expect(isUploadOcrJob(job())).toBe(true);
    });

    it('does not take a job of the old folder / file OCR routes for an upload job', () => {
        expect(isUploadOcrJob({ cPath: 'doc/x.pdf', nBundledetailid: DOC, data: { nCaseid: CASE, nMasterid: USER } })).toBe(false);
        expect(isUploadOcrJob(null)).toBe(false);
        expect(isUploadOcrJob({ ...job(), cSource: 'folder' })).toBe(false);
    });

    it('retries a few times with growing waits, and does not keep finished jobs', () => {
        expect(OCR_HANDOFF_OPTIONS).toMatchObject({ attempts: 5, backoff: { type: 'exponential', delay: 30_000 }, removeOnComplete: true });
    });
});

describe('OcrHandoffService.start', () => {
    it('starts one automatic run for the file, by the person who uploaded it, with the default engine', async () => {
        const f = fixture();
        await expect(f.service.start(job())).resolves.toEqual({ started: true, nProcessid: RUN });
        expect(f.db.executeRef).toHaveBeenCalledTimes(1);
        expect(f.db.executeRef).toHaveBeenCalledWith('ocr3_start', {
            nCaseid: CASE, jFiles: [DOC], nMasterid: USER, cTrigger: 'automatic', cEngine: 'ppocr', cLanguages: 'eng',
        });
    });

    it('tells the upload page the run it went to', async () => {
        const f = fixture();
        await f.service.start(job());
        expect(f.utility.emit).toHaveBeenCalledTimes(1);
        expect(f.utility.emit).toHaveBeenCalledWith({
            event: 'OCR-JOB',
            data: { identifier: 'file.pdf_abc', nMasterid: USER, nCaseid: CASE, nBundledetailid: DOC, nUDid: DETAIL, nProcessid: RUN },
        });
    });

    it('a refused start (e.g. not a finished PDF) is reported as OCR-ERROR with the reason, and not retried', async () => {
        const f = fixture({ success: true, data: [[{ msg: -1, value: 'There is no PDF to read here.' }]] });
        await expect(f.service.start(job())).resolves.toEqual({ started: false, reason: 'There is no PDF to read here.' });
        expect(f.utility.emit).toHaveBeenCalledWith({
            event: 'OCR-ERROR',
            data: { identifier: 'file.pdf_abc', nMasterid: USER, nCaseid: CASE, nBundledetailid: DOC, nUDid: DETAIL, cReason: 'There is no PDF to read here.' },
        });
        expect(f.log.error).toHaveBeenCalled();
    });

    it('a database that does not answer throws, so Bull tries again, and tells the page nothing yet', async () => {
        const f = fixture({ success: false, error: 'connection refused' });
        await expect(f.service.start(job())).rejects.toThrow('OCR could not be started');
        expect(f.utility.emit).not.toHaveBeenCalled();
    });

    it('an answer with no row is treated like no answer', async () => {
        const f = fixture({ success: true, data: [[]] });
        await expect(f.service.start(job())).rejects.toThrow('OCR could not be started');
        expect(f.utility.emit).not.toHaveBeenCalled();
    });

    it.each([
        ['nCaseid', { nCaseid: 'not-a-uuid' }],
        ['nBundledetailid', { nBundledetailid: '' }],
        ['nMasterid', { nMasterid: undefined }],
    ])('a job without a valid %s never reaches the database and is reported as not searchable', async (_name, over) => {
        const f = fixture();
        await expect(f.service.start(job(over))).resolves.toEqual({ started: false, reason: 'The request is not valid.' });
        expect(f.db.executeRef).not.toHaveBeenCalled();
        expect(f.utility.emit).toHaveBeenCalledWith(expect.objectContaining({ event: 'OCR-ERROR' }));
    });
});

// Quick OCR (owner yes 2026-12-17): the page's OCR quality rides in the job; Quick asks et_ocr3_start for Tesseract,
// which the run records (ProcessRun jSummary.cEngine, OcrJob.cEngine) for Admin > Processes and the progress page.
describe('upload OCR quality: Standard (PP-OCR) or Quick (Tesseract)', () => {
    it('a Quick upload job says so; it is otherwise the same job', () => {
        expect(job({ cOcrquality: 'quick' })).toEqual({
            cSource: 'upload', nBundledetailid: DOC,
            data: { nCaseid: CASE, nMasterid: USER, identifier: 'file.pdf_abc', nUDid: DETAIL, nUPid: 'up-1', cOcrquality: 'quick' },
        });
        expect(isUploadOcrJob(job({ cOcrquality: 'quick' }))).toBe(true);
    });

    it.each([['standard'], [undefined], ['tesseract'], ['QUICK'], [{ evil: true }]])(
        'a %p job carries no quality: exactly the job of before Quick existed', (value) => {
            expect(job({ cOcrquality: value }).data).not.toHaveProperty('cOcrquality');
            expect(job({ cOcrquality: value })).toEqual(job());
        });

    it('Quick starts the run with Tesseract', async () => {
        const f = fixture();
        await expect(f.service.start(job({ cOcrquality: 'quick' }))).resolves.toEqual({ started: true, nProcessid: RUN });
        expect(f.db.executeRef).toHaveBeenCalledWith('ocr3_start', {
            nCaseid: CASE, jFiles: [DOC], nMasterid: USER, cTrigger: 'automatic', cEngine: 'tesseract', cLanguages: 'eng',
        });
    });

    it('Standard, or a job queued before Quick existed, starts the run with PP-OCR', async () => {
        const f = fixture();
        await f.service.start(job({ cOcrquality: 'standard' }));
        await f.service.start(job());
        expect(f.db.executeRef.mock.calls.map(([, p]) => p.cEngine)).toEqual(['ppocr', 'ppocr']);
    });

    it.each([['tesseract'], ['gpu'], ["ppocr','x"], [{ cEngine: 'tesseract' }], [1]])(
        'a queued job whose quality was changed to %p is read with PP-OCR: only the exact word quick picks Tesseract',
        async (value) => {
            const f = fixture();
            const tampered = job();
            (tampered.data as Record<string, unknown>).cOcrquality = value;
            await f.service.start(tampered);
            expect(f.db.executeRef).toHaveBeenCalledWith('ocr3_start', expect.objectContaining({ cEngine: 'ppocr' }));
        });

    it('the log says which engine the run was asked for', async () => {
        const f = fixture();
        await f.service.start(job({ cOcrquality: 'quick' }));
        expect(f.log.info).toHaveBeenCalledWith(expect.stringContaining('Quick (tesseract)'), expect.any(String));
    });
});
