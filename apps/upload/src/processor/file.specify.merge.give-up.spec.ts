/**
 * Join given up (found with BT-7, 2026-12-18): the join queue 'file-specific-merge' kept Bull's default of one stall, so
 * a second restart during the same join failed the job outside the processor. Nothing told the page or Admin > Processes:
 * the row stayed "Assembling on the server" for ever.
 *
 *  - The queue now allows 10 interruptions of one join (each try starts the join afresh; BT-7 removes the earlier try's
 *    temporary file), as BT-1 did for ZIPs.
 *  - When Bull still gives up, FileMergeProcessor.onJoinFailed sends MERGING-FAILED (the page marks the row failed) and
 *    marks the file failed in Processes, saying why.
 */
import * as fs from 'fs';
import * as path from 'path';

import { FileMergeProcessor } from './file.specify.merge.processor';
import { JOIN_GIVE_UP_WORDS, JOIN_QUEUE, JOIN_QUEUE_OPTIONS, JOIN_QUEUE_SETTINGS, JOIN_STALL_WORDS } from './join-queue';

const ID = 'file_9f8e7d6c5b4a.PDF_2b8c7a9e-4f1d-4c3a-9d2e-7a6b5c4d3e2f';
const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
const stalled = () => new Error('job stalled more than allowable limit');

describe('a join Bull gives up on is reported, not left "Assembling"', () => {
  let logs: { info: jest.Mock; error: jest.Mock; warn: jest.Mock };
  let utility: { emit: jest.Mock };
  let runs: { fileFailed: jest.Mock };

  const processor = (withRuns = true) =>
    new FileMergeProcessor({} as any, {} as any, utility as any, { add: jest.fn() } as any, config as any, logs as any, withRuns ? (runs as any) : undefined);
  const joinJob = (data: Record<string, unknown> = {}) => ({
    id: 42,
    data: { fileId: ID, nUPid: 'up-1', nMasterid: 'user-1', path: 'doc/caseX/file.PDF', strict: true, total: 3, expectedBytes: 10, ...data },
  });

  beforeEach(() => {
    logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
    utility = { emit: jest.fn() };
    runs = { fileFailed: jest.fn(async () => undefined) };
  });

  describe('the join queue', () => {
    it('is file-specific-merge and allows 10 interruptions of one join', () => {
      expect(JOIN_QUEUE).toBe('file-specific-merge');
      expect(JOIN_QUEUE_SETTINGS.maxStalledCount).toBe(10);
      expect(JOIN_QUEUE_OPTIONS.name).toBe('file-specific-merge');
      expect(JOIN_QUEUE_OPTIONS.settings.maxStalledCount).toBe(10);
    });

    it('keeps the job options and limiter it had', () => {
      expect(JOIN_QUEUE_OPTIONS.defaultJobOptions).toEqual({ removeOnComplete: true, removeOnFail: true });
      expect(JOIN_QUEUE_OPTIONS.limiter).toEqual({ max: 1000, duration: 60_000 });
    });

    it('leaves its settings object writable (Bull fills in its own defaults on it)', () => {
      expect(Object.isFrozen(JOIN_QUEUE_OPTIONS.settings)).toBe(false);
      expect(() => Object.assign(JOIN_QUEUE_OPTIONS.settings, { backoffStrategies: {} })).not.toThrow();
      delete (JOIN_QUEUE_OPTIONS.settings as any).backoffStrategies;
    });

    it('is the one the upload module registers', () => {
      const src = fs.readFileSync(path.join(__dirname, '..', 'upload.module.ts'), 'utf8');
      expect(src).toContain('JOIN_QUEUE_OPTIONS');
      expect(src).not.toMatch(/name:\s*'file-specific-merge'/);
    });
  });

  describe('onJoinFailed', () => {
    it('after too many restarts: tells the page (MERGING-FAILED) and Processes why', async () => {
      await processor().onJoinFailed(joinJob() as any, stalled());
      expect(utility.emit).toHaveBeenCalledWith({ event: 'MERGING-FAILED', data: { identifier: ID, nMasterid: 'user-1' } });
      expect(runs.fileFailed).toHaveBeenCalledWith('up-1', ID, JOIN_STALL_WORDS, {});
      expect(JOIN_STALL_WORDS).toMatch(/restarted too many times/);
      expect(JOIN_STALL_WORDS).toMatch(/upload the file again/i);
    });

    it('for any other failure Bull reports: tells the page and Processes in general words', async () => {
      await processor().onJoinFailed(joinJob() as any, new Error('Missing process handler for job type merge'));
      expect(utility.emit).toHaveBeenCalledWith({ event: 'MERGING-FAILED', data: { identifier: ID, nMasterid: 'user-1' } });
      expect(runs.fileFailed).toHaveBeenCalledWith('up-1', ID, JOIN_GIVE_UP_WORDS, {});
    });

    it('a job without a file says nothing to the page', async () => {
      await processor().onJoinFailed({ id: 1, data: {} } as any, stalled());
      expect(utility.emit).not.toHaveBeenCalled();
      expect(runs.fileFailed).not.toHaveBeenCalled();
    });

    it('works without Processes runs', async () => {
      await expect(processor(false).onJoinFailed(joinJob() as any, stalled())).resolves.toBeUndefined();
      expect(utility.emit).toHaveBeenCalledTimes(1);
    });

    it('never throws, even when telling the page fails', async () => {
      utility.emit.mockImplementation(() => { throw new Error('kafka down'); });
      runs.fileFailed.mockRejectedValue(new Error('db down'));
      await expect(processor().onJoinFailed(joinJob() as any, stalled())).resolves.toBeUndefined();
    });

    it('Processes is told even when telling the page fails', async () => {
      utility.emit.mockImplementation(() => { throw new Error('kafka down'); });
      await processor().onJoinFailed(joinJob() as any, stalled());
      expect(runs.fileFailed).toHaveBeenCalledWith('up-1', ID, JOIN_STALL_WORDS, {});
    });
  });
});
