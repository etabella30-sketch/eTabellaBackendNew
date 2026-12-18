/**
 * BT-4 (big tests 2026-12-18, rechecked): a copy to storage that failed all its tries was deleted with its job
 * (removeOnFail: true) and nothing recorded it; the document stayed complete, its file only on the server's disk.
 * Owner's choice 2026-12-18 "keep job and log it": every producer of 'filecopy-process' jobs uses the same options,
 * which keep a job that failed for good (30 days, at most 10,000), and the copy processor writes one clear error line
 * when the last try fails. Tries that will be retried are not reported as failures.
 */
import * as fs from 'fs';
import * as path from 'path';

import { FileCopyProcessor } from './copy-file.processor';
import { FILE_COPY_KEEP_FAILED_DAYS, fileCopyJobOptions, isFinalAttempt } from '../services/filecopy/file-copy-job';

const DOC = '11111111-1111-4111-8111-111111111111';
const UP = '22222222-2222-4222-8222-222222222222';

function fixture() {
    const logService = { error: jest.fn(), info: jest.fn() };
    const processor = new FileCopyProcessor({ copyFile: jest.fn() } as any, { add: jest.fn() } as any, logService as any);
    return { processor, logService };
}

const failedJob = (attemptsMade: number, over: Record<string, unknown> = {}) => ({
    id: '42', name: '__default__', attemptsMade, opts: { attempts: 3 },
    data: { cPath: `doc/case1/file_1.pdf`, nBundledetailid: DOC, nUPid: UP }, ...over,
});

describe('storage copies that fail for good are kept and logged (BT-4)', () => {
    let consoleError: jest.SpyInstance;
    beforeEach(() => { consoleError = jest.spyOn(console, 'error').mockImplementation(() => undefined); });
    afterEach(() => consoleError.mockRestore());

    describe('fileCopyJobOptions', () => {
        it('retries 3 times 5 minutes apart, keeps a job that failed for good (30 days, at most 10,000), drops finished ones', () => {
            expect(fileCopyJobOptions()).toEqual({
                removeOnComplete: true,
                removeOnFail: { age: 30 * 24 * 3600, count: 10_000 },
                timeout: 60 * 60 * 1000,
                attempts: 3,
                backoff: 5 * 60 * 1000,
            });
            expect(FILE_COPY_KEEP_FAILED_DAYS).toBe(30);
        });

        it('gives a new object each time (Bull may change what it is given)', () => {
            const a = fileCopyJobOptions();
            (a as any).attempts = 99;
            (a.removeOnFail as any).age = 1;
            expect(fileCopyJobOptions().attempts).toBe(3);
            expect(fileCopyJobOptions().removeOnFail).toEqual({ age: 30 * 24 * 3600, count: 10_000 });
        });
    });

    describe('isFinalAttempt (at the failed event Bull has already counted the try)', () => {
        it.each([[1, false], [2, false], [3, true], [4, true]])('try %p of 3: final %p', (made, final) => {
            expect(isFinalAttempt({ attemptsMade: made, opts: { attempts: 3 } } as any)).toBe(final);
        });

        it('a job without attempts has one try', () => {
            expect(isFinalAttempt({ attemptsMade: 1, opts: {} } as any)).toBe(true);
        });
    });

    describe('FileCopyProcessor.onFailed', () => {
        it('the last try: one error line names the document, the file, the upload, the tries, the reason and the kept job', () => {
            const f = fixture();
            f.processor.onFailed(failedJob(3) as any, new Error('File storage copy failed'));
            expect(f.logService.error).toHaveBeenCalledTimes(1);
            const [words, app] = f.logService.error.mock.calls[0];
            expect(app).toBe('upload/storage-copy');
            expect(words).toBe(`STORAGE-COPY-FAILED: document ${DOC}, file doc/case1/file_1.pdf, upload ${UP}, after 3 tries: `
                + `File storage copy failed. The copy job is kept for 30 days (job 42) so it can be retried.`);
            expect(consoleError).toHaveBeenCalledWith(words);
        });

        it('a try that will be retried is not reported as a failure', () => {
            const f = fixture();
            f.processor.onFailed(failedJob(1) as any, new Error('File storage copy failed'));
            f.processor.onFailed(failedJob(2) as any, new Error('File storage copy failed'));
            expect(f.logService.error).not.toHaveBeenCalled();
            expect(consoleError).not.toHaveBeenCalled();
        });

        it('a copy queued without a document or upload (OCR output) still names what it has', () => {
            const f = fixture();
            f.processor.onFailed(failedJob(3, { data: { cPath: 'doc/case1/file_2.pdf' } }) as any, new Error('boom'));
            expect(f.logService.error.mock.calls[0][0]).toContain('STORAGE-COPY-FAILED: document ?, file doc/case1/file_2.pdf, upload ?, after 3 tries: boom.');
        });

        it('old notification jobs still draining on this queue are not storage copies', () => {
            const f = fixture();
            f.processor.onFailed(failedJob(3, { name: 'document-notification' }) as any, new Error('boom'));
            expect(f.logService.error).not.toHaveBeenCalled();
        });

        it('never throws, even when the log cannot be written', () => {
            const f = fixture();
            f.logService.error.mockImplementation(() => { throw new Error('log down'); });
            expect(() => f.processor.onFailed(failedJob(3) as any, new Error('boom'))).not.toThrow();
            expect(() => f.processor.onFailed(undefined as any, undefined as any)).not.toThrow();
        });
    });

    describe('every producer of storage copies uses the shared options', () => {
        const SRC = path.join(__dirname, '..');
        it.each([
            'processor/merge.processor.ts',
            'services/nativefileconvert/nativefileconvert.service.ts',
            'services/ocr/ocr.service.ts',
        ])('%s', file => {
            const text = fs.readFileSync(path.join(SRC, file), 'utf8');
            const adds = text.split('\n').filter(line => /fileCopyQueue\.add\(/.test(line) && !/^\s*\/\//.test(line));
            expect(adds.length).toBeGreaterThan(0);
            for (const line of adds) expect(line).toContain('fileCopyJobOptions()');
        });
    });
});
