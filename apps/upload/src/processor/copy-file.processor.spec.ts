import { FileCopyProcessor } from './copy-file.processor';
import { OCR_HANDOFF_OPTIONS, uploadOcrJob } from '../services/ocr/ocr-handoff';

// The 3.0 OCR worker reads the stored copy of a file (its first storage version), so OCR asked for on upload is
// started only after the copy to storage has finished. A retry after the copy must not store the file again.

const CASE = '44444444-4444-4444-8444-444444444444';
const DOC = '11111111-1111-4111-8111-111111111111';
const USER = '33333333-3333-4333-8333-333333333333';

function fixture() {
    const fileService = { copyFile: jest.fn().mockResolvedValue(true) };
    const ocrQueue = { add: jest.fn().mockResolvedValue({}) };
    const processor = new FileCopyProcessor(fileService as any, ocrQueue as any);
    let saved: any;
    const makeJob = (data: any) => ({ data: { ...data }, update: jest.fn(async (next) => { saved = { ...next }; }) });
    return { fileService, ocrQueue, processor, makeJob, saved: () => saved };
}

const base = { cPath: 'doc/case1/file_1.pdf', converttype: undefined, nBundledetailid: DOC, nUPid: 'up' };
const ocr = uploadOcrJob({ nCaseid: CASE, nBundledetailid: DOC, nMasterid: USER, identifier: 'id' });

it('a file without OCR is copied as before and nothing else is queued', async () => {
    const f = fixture();
    const job = f.makeJob(base);
    await f.processor.handleCopyFile(job as any);
    expect(f.fileService.copyFile).toHaveBeenCalledWith('doc/case1/file_1.pdf', undefined, null, DOC, null, null, null, 'up');
    expect(f.ocrQueue.add).not.toHaveBeenCalled();
    expect(job.update).not.toHaveBeenCalled();
});

it('a replacement already stored before its document was switched (stored: true) is not sent to storage again', async () => {
    const f = fixture();
    await f.processor.handleCopyFile(f.makeJob({ ...base, stored: true }) as any);
    expect(f.fileService.copyFile).toHaveBeenCalledWith('doc/case1/file_1.pdf', undefined, null, DOC, null, null, null, 'up', null, null, false, true);
});

it('a file with OCR asked for is copied first, then its OCR start is queued', async () => {
    const f = fixture();
    await f.processor.handleCopyFile(f.makeJob({ ...base, ocr }) as any);
    expect(f.ocrQueue.add).toHaveBeenCalledWith(ocr, OCR_HANDOFF_OPTIONS);
    expect(f.fileService.copyFile.mock.invocationCallOrder[0]).toBeLessThan(f.ocrQueue.add.mock.invocationCallOrder[0]);
});

it.each([false, undefined, { msg: 1 }])('a failed copy (%p) queues no OCR and throws for a retry', async (result) => {
    const f = fixture();
    f.fileService.copyFile.mockResolvedValue(result);
    await expect(f.processor.handleCopyFile(f.makeJob({ ...base, ocr }) as any)).rejects.toThrow('File storage copy failed');
    expect(f.ocrQueue.add).not.toHaveBeenCalled();
});

it('when queueing the OCR start fails after the copy, the retry queues it without copying the file again', async () => {
    const f = fixture();
    f.ocrQueue.add.mockRejectedValueOnce(new Error('queue unavailable'));
    const first = f.makeJob({ ...base, ocr });
    await expect(f.processor.handleCopyFile(first as any)).rejects.toThrow('queue unavailable');
    expect(f.saved()).toMatchObject({ copied: true });
    await f.processor.handleCopyFile(f.makeJob(f.saved()) as any);
    expect(f.fileService.copyFile).toHaveBeenCalledTimes(1);
    expect(f.ocrQueue.add).toHaveBeenCalledTimes(2);
});
