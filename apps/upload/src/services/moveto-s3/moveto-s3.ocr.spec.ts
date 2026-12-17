import { MovetoS3Service } from './moveto-s3.service';
import { uploadOcrJob } from '../ocr/ocr-handoff';

// ZIP entries (OCR plan item 2f): the OCR start of an entry is queued only after its copy to storage, because the
// 3.0 OCR worker reads the stored copy. It used to be queued before the copy, for the 2.0 OCR app.

const CASE = '44444444-4444-4444-8444-444444444444';
const DOC = '11111111-1111-4111-8111-111111111111';
const CONVERTED = '22222222-2222-4222-8222-222222222222';
const USER = '33333333-3333-4333-8333-333333333333';
const DETAIL = '77777777-7777-4777-8777-777777777777';

function fixture() {
    const copy = { copyFile: jest.fn().mockResolvedValue(true) };
    const ocrService = { ocrQueue: jest.fn().mockResolvedValue({}) };
    const logService = { info: jest.fn(), error: jest.fn() };
    const service: MovetoS3Service = Object.assign(Object.create(MovetoS3Service.prototype), {
        fileService: copy, ocrService, logService, config: { get: () => '/fixtures/' },
        convertService: { convertLog: jest.fn(), convertToPdf: jest.fn().mockResolvedValue(true), filedataProcess: jest.fn().mockResolvedValue(true) },
        fileVerificationService: { verifyFile: jest.fn().mockResolvedValue({ isValidate: true, totalpages: 1 }) },
        fTypes: ['docx'],
    });
    const job: any = { nUPid: 'upload', converttype: 'N', bIsocr: true, nCaseid: CASE, nUserid: USER, identifier: 'zip-id', nUDid: DETAIL };
    const item: any = { cSavepath: 'doc/entry.pdf', nBundledetailid: DOC };
    return { service, copy, ocrService, logService, job, item };
}

beforeEach(() => jest.spyOn(console, 'log').mockImplementation(() => undefined));
afterEach(() => jest.restoreAllMocks());

it('queues the OCR start of a PDF entry after its copy, as an upload job', async () => {
    const f = fixture();
    await expect(f.service.MovingToS3(f.job, 'N', f.item, '/fixtures/doc/entry.pdf')).resolves.toBe(true);
    expect(f.ocrService.ocrQueue).toHaveBeenCalledWith(
        uploadOcrJob({ nCaseid: CASE, nBundledetailid: DOC, nMasterid: USER, identifier: 'zip-id', nUDid: DETAIL, nUPid: 'upload' }));
    expect(f.copy.copyFile.mock.invocationCallOrder[0]).toBeLessThan(f.ocrService.ocrQueue.mock.invocationCallOrder[0]);
});

// Quick OCR (2026-12-17): the ZIP's OCR quality (cOcrquality on the job detail, from the unpacking job) rides in the start.
it('a PDF entry of a ZIP uploaded with OCR quality Quick: its OCR start says Quick', async () => {
    const f = fixture();
    await f.service.MovingToS3({ ...f.job, cOcrquality: 'quick' }, 'N', f.item, '/fixtures/doc/entry.pdf');
    expect(f.ocrService.ocrQueue).toHaveBeenCalledWith(uploadOcrJob({
        nCaseid: CASE, nBundledetailid: DOC, nMasterid: USER, identifier: 'zip-id', nUDid: DETAIL, nUPid: 'upload', cOcrquality: 'quick',
    }));
    expect(f.ocrService.ocrQueue.mock.calls[0][0].data.cOcrquality).toBe('quick');
});

it('a PDF entry of a ZIP uploaded with OCR quality Standard or an unknown one: its OCR start is Standard', async () => {
    const f = fixture();
    await f.service.MovingToS3({ ...f.job, cOcrquality: 'standard' }, 'N', f.item, '/fixtures/doc/entry.pdf');
    await f.service.MovingToS3({ ...f.job, cOcrquality: 'tesseract' }, 'N', f.item, '/fixtures/doc/entry.pdf');
    for (const [job] of f.ocrService.ocrQueue.mock.calls) expect(job.data).not.toHaveProperty('cOcrquality');
});

it('a failed copy queues no OCR', async () => {
    const f = fixture();
    f.copy.copyFile.mockResolvedValue(false);
    await expect(f.service.MovingToS3(f.job, 'N', f.item, '/fixtures/doc/entry.pdf')).rejects.toThrow('File storage copy failed');
    expect(f.ocrService.ocrQueue).not.toHaveBeenCalled();
});

it('a converted entry is read under its converted document', async () => {
    const f = fixture();
    f.item.cSavepath = 'doc/entry.docx';
    jest.spyOn(f.service, 'convert').mockImplementation(async (_job, item) => {
        item.cSavepath = 'doc/entry.pdf'; item.nNewBundledetailid = CONVERTED; return true;
    });
    await f.service.MovingToS3(f.job, 'C', f.item, '/fixtures/doc/entry.docx');
    expect(f.ocrService.ocrQueue).toHaveBeenCalledWith(expect.objectContaining({ nBundledetailid: CONVERTED }));
});

it('no OCR asked for, or not a PDF: nothing queued', async () => {
    const f = fixture();
    await f.service.MovingToS3({ ...f.job, bIsocr: false }, 'N', f.item, '/fixtures/doc/entry.pdf');
    await f.service.MovingToS3(f.job, 'N', { ...f.item, cSavepath: 'doc/entry.txt' }, '/fixtures/doc/entry.txt');
    expect(f.ocrService.ocrQueue).not.toHaveBeenCalled();
});

it('when the OCR start cannot be queued, the stored entry is kept (no second copy) and marked OCR failed', async () => {
    const f = fixture();
    f.ocrService.ocrQueue.mockRejectedValue(new Error('queue unavailable'));
    await expect(f.service.MovingToS3(f.job, 'N', f.item, '/fixtures/doc/entry.pdf')).resolves.toBe(true);
    expect(f.copy.copyFile).toHaveBeenCalledTimes(1);
    expect(f.job.cStatus).toBe('OF');
    expect(f.logService.error).toHaveBeenCalled();
});
