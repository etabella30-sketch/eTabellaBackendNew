import { ChunksUploadService } from './chunks-upload.service';

/**
 * 2026-12-17: the upload app empties its queues every time it starts (ChunksUploadService.onModuleInit → clearQueue).
 * Since 2f the 'fileocr-process' queue carries the OCR hand-off of a file that is already stored: start one 3.0 OCR
 * run for it, retried 5 times. A restart while a hand-off is waiting, waiting to retry or being sent dropped it, so
 * that file was never made searchable and the upload row never heard back. Those hand-offs must survive start-up;
 * a hand-off that ran twice is safe because et_ocr3_start refuses a file already waiting for OCR or being read.
 * Finished and failed hand-offs are still cleared, and the merge and convert queues are cleared as before.
 */
describe('ChunksUploadService.clearQueue (start-up)', () => {
  const queue = () => ({ clean: jest.fn().mockResolvedValue([]) });
  let ctx: { fileMergeQueue: ReturnType<typeof queue>; fileocrQueue: ReturnType<typeof queue>; convertQueue: ReturnType<typeof queue> };

  const cleaned = (q: ReturnType<typeof queue>) => q.clean.mock.calls.map(([grace, state]) => `${grace}:${state}`).sort();

  beforeEach(async () => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    ctx = { fileMergeQueue: queue(), fileocrQueue: queue(), convertQueue: queue() };
    await ChunksUploadService.prototype.clearQueue.call(ctx);
  });

  afterEach(() => jest.restoreAllMocks());

  it('keeps OCR hand-offs that are waiting, waiting to retry or being sent', () => {
    for (const state of ['wait', 'delayed', 'active']) {
      expect(cleaned(ctx.fileocrQueue)).not.toContain(`0:${state}`);
    }
  });

  it('still clears finished and failed OCR hand-offs', () => {
    expect(cleaned(ctx.fileocrQueue)).toEqual(['0:completed', '0:failed']);
  });

  it('still clears the merge and convert queues in every state, as before', () => {
    const all = ['0:active', '0:completed', '0:delayed', '0:failed', '0:wait'];
    expect(cleaned(ctx.fileMergeQueue)).toEqual(all);
    expect(cleaned(ctx.convertQueue)).toEqual(all);
  });
});
