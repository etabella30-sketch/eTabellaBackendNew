import * as fs from 'fs';
import * as path from 'path';
import * as _ from 'lodash';
import { UnzipProcessor } from './unzip.processor';
import {
  UNZIP_QUEUE, UNZIP_QUEUE_OPTIONS, UNZIP_QUEUE_SETTINGS, UNZIP_STALL_WORDS, isStallLimit,
} from '../services/zip/unzip-queue';

/**
 * BT-1 (big tests 2026-12-18): a ZIP whose unpacking was interrupted twice (two restarts or crashes of the upload
 * server) was failed by Bull with "job stalled more than allowable limit". The processor's own catch never ran, so
 * nothing marked the job failed, told the page or closed the Processes run: the row stayed "Unpacking…" for ever.
 */
describe('ZIP unpacking survives restarts and never stops silently (BT-1)', () => {
  describe('queue settings', () => {
    it('keeps the queue name the merge processor adds jobs to', () => {
      expect(UNZIP_QUEUE).toBe('unzip-process');
      expect(UNZIP_QUEUE_OPTIONS.name).toBe('unzip-process');
    });

    it('lets a job be picked up again after many restarts, not only one', () => {
      expect(UNZIP_QUEUE_OPTIONS.settings.maxStalledCount).toBeGreaterThanOrEqual(10);
    });

    it('holds the job lock long enough that a busy unpack is not taken for a stalled one', () => {
      expect(UNZIP_QUEUE_OPTIONS.settings.lockDuration).toBeGreaterThanOrEqual(120_000);
      expect(UNZIP_QUEUE_OPTIONS.settings.stalledInterval).toBeLessThanOrEqual(UNZIP_QUEUE_OPTIONS.settings.lockDuration);
    });

    it('keeps the earlier job defaults and rate limit', () => {
      expect(UNZIP_QUEUE_OPTIONS.defaultJobOptions).toEqual({ removeOnComplete: true, removeOnFail: true });
      expect(UNZIP_QUEUE_OPTIONS.limiter).toEqual({ max: 1000, duration: 60_000 });
    });

    it('cannot be swapped at run time, and its settings hold the agreed values', () => {
      expect(Object.isFrozen(UNZIP_QUEUE_OPTIONS)).toBe(true);
      expect(Object.isFrozen(UNZIP_QUEUE_SETTINGS)).toBe(true);
      expect(UNZIP_QUEUE_OPTIONS.settings).toEqual(expect.objectContaining({ ...UNZIP_QUEUE_SETTINGS }));
    });

    it('gives Bull a settings object it can fill in (Bull 4 runs _.defaults on it in strict mode)', () => {
      // A frozen object here made the queue constructor throw and the upload server fail to start.
      expect(Object.isExtensible(UNZIP_QUEUE_OPTIONS.settings)).toBe(true);
      const settings = { ...UNZIP_QUEUE_OPTIONS.settings };
      expect(() => {
        'use strict';
        const filled: any = _.defaults(settings, { lockDuration: 30000, maxStalledCount: 1, guardInterval: 5000 });
        filled.lockRenewTime = filled.lockRenewTime || filled.lockDuration / 2;
      }).not.toThrow();
      expect(settings).toEqual(expect.objectContaining({ maxStalledCount: 20, lockDuration: 120_000, guardInterval: 5000 }));
    });

    it('is the options the upload module registers the queue with', () => {
      const source = fs.readFileSync(path.join(__dirname, '..', 'upload.module.ts'), 'utf8');
      expect(source).toContain('BullModule.registerQueue(UNZIP_QUEUE_OPTIONS)');
      expect(source).not.toMatch(/name:\s*'unzip-process'/);
    });
  });

  describe('isStallLimit', () => {
    it('recognises Bull\'s stall-limit failure', () => {
      expect(isStallLimit(new Error('job stalled more than allowable limit'))).toBe(true);
      expect(isStallLimit('job stalled more than allowable limit')).toBe(true);
    });

    it('ignores every other failure and empty input', () => {
      expect(isStallLimit(new Error('ZIP archive could not be opened'))).toBe(false);
      expect(isStallLimit(undefined)).toBe(false);
      expect(isStallLimit(null)).toBe(false);
    });
  });

  describe('onFailed', () => {
    let processor: UnzipProcessor;
    let fileInfo: any;
    let utility: any;
    let runs: any;
    let logs: any;
    const job: any = { data: { nJobid: 'job-1', nUPid: 'upload-1', nUDid: 'detail-1', identifier: 'zip-1' } };
    const stalled = new Error('job stalled more than allowable limit');

    beforeEach(() => {
      jest.spyOn(console, 'log').mockImplementation(() => undefined);
      fileInfo = {
        getJobDetail: jest.fn(async () => ({ nJobid: 'job-1', identifier: 'zip-1', nUserid: 'owner' })),
        jobFailed: jest.fn(async () => ({ msg: 1 })),
      };
      utility = { emit: jest.fn() };
      runs = { zipFinished: jest.fn(async () => undefined) };
      logs = { info: jest.fn(), error: jest.fn() };
      processor = new UnzipProcessor(fileInfo, utility, {} as any, logs, {} as any, runs);
    });

    afterEach(() => jest.restoreAllMocks());

    it('marks the job failed, tells the page why and closes the Processes run', async () => {
      await processor.onFailed(job, stalled);
      expect(fileInfo.jobFailed).toHaveBeenCalledWith('job-1');
      expect(utility.emit).toHaveBeenCalledWith({ event: 'ZIP-FAILED', data: expect.objectContaining({
        identifier: 'zip-1', nJobid: 'job-1', nMasterid: 'owner', code: 'stalled', message: UNZIP_STALL_WORDS,
      }) });
      await new Promise(resolve => setImmediate(resolve));
      expect(runs.zipFinished).toHaveBeenCalledWith('upload-1', 'zip-1', false, UNZIP_STALL_WORDS, undefined);
      expect(logs.error).toHaveBeenCalled();
    });

    it('tells the user what happened to the files and how to add the rest', () => {
      expect(UNZIP_STALL_WORDS).toMatch(/restarted/i);
      expect(UNZIP_STALL_WORDS).toMatch(/stay in the case/i);
      expect(UNZIP_STALL_WORDS).toMatch(/Skip/);
    });

    it('does nothing for a failure the unpacking already handled itself', async () => {
      await processor.onFailed(job, new Error('ZIP archive could not be opened'));
      expect(fileInfo.getJobDetail).not.toHaveBeenCalled();
      expect(fileInfo.jobFailed).not.toHaveBeenCalled();
      expect(utility.emit).not.toHaveBeenCalled();
      expect(runs.zipFinished).not.toHaveBeenCalled();
    });

    it('still tells the page when the job row cannot be read, using the job\'s own identifier', async () => {
      fileInfo.getJobDetail.mockRejectedValueOnce(new Error('database down'));
      await expect(processor.onFailed(job, stalled)).resolves.toBeUndefined();
      expect(fileInfo.jobFailed).toHaveBeenCalledWith('job-1');
      expect(utility.emit).toHaveBeenCalledWith({ event: 'ZIP-FAILED', data: expect.objectContaining({
        identifier: 'zip-1', nJobid: 'job-1', code: 'stalled',
      }) });
    });

    it('never throws, even when marking the job failed fails', async () => {
      fileInfo.jobFailed.mockRejectedValueOnce(new Error('database down'));
      utility.emit.mockImplementationOnce(() => { throw new Error('kafka down'); });
      await expect(processor.onFailed(job, stalled)).resolves.toBeUndefined();
    });

    it('ignores a job with no job id', async () => {
      await processor.onFailed({ data: {} } as any, stalled);
      expect(fileInfo.jobFailed).not.toHaveBeenCalled();
      expect(utility.emit).not.toHaveBeenCalled();
    });

    it('works without the Processes runs service', async () => {
      const bare = new UnzipProcessor(fileInfo, utility, {} as any, logs, {} as any);
      await expect(bare.onFailed(job, stalled)).resolves.toBeUndefined();
      expect(utility.emit).toHaveBeenCalledWith(expect.objectContaining({ event: 'ZIP-FAILED' }));
    });
  });
});
