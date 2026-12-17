import { OcrProcessor } from './ocrread.processor';
import { uploadOcrJob } from '../services/ocr/ocr-handoff';

// The 'fileocr-process' queue: jobs from an upload start a 3.0 OCR run; anything else (the old folder / file OCR
// routes of this app, which skip the "Run OCR" permission of the Documents screen) starts nothing.

const CASE = '44444444-4444-4444-8444-444444444444';
const DOC = '11111111-1111-4111-8111-111111111111';
const USER = '33333333-3333-4333-8333-333333333333';

function fixture() {
    const handoff = { start: jest.fn().mockResolvedValue({ started: true, nProcessid: 'run' }) };
    const log = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
    return { handoff, log, processor: new OcrProcessor(handoff as any, log as any) };
}

it('an upload job starts a run through the hand-off', async () => {
    const f = fixture();
    const data = uploadOcrJob({ nCaseid: CASE, nBundledetailid: DOC, nMasterid: USER, identifier: 'id' });
    await f.processor.handleOCR({ data } as any);
    expect(f.handoff.start).toHaveBeenCalledWith(data);
});

it('a failed start is thrown on, so Bull retries the job', async () => {
    const f = fixture();
    f.handoff.start.mockRejectedValue(new Error('OCR could not be started'));
    const data = uploadOcrJob({ nCaseid: CASE, nBundledetailid: DOC, nMasterid: USER });
    await expect(f.processor.handleOCR({ data } as any)).rejects.toThrow('OCR could not be started');
});

it('a job of the old folder / file OCR routes starts nothing and is not retried', async () => {
    const f = fixture();
    const old = { cPath: 'doc/x.pdf', nBundledetailid: DOC, data: { nCaseid: CASE, nMasterid: USER, nOcrtype: 1 } };
    await expect(f.processor.handleOCR({ data: old } as any)).resolves.toBeUndefined();
    expect(f.handoff.start).not.toHaveBeenCalled();
    expect(f.log.error).toHaveBeenCalled();
});
