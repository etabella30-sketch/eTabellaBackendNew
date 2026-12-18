/**
 * The 'unzip-process' queue (BT-1, big tests 2026-12-18).
 *
 * A job "stalls" when the upload server stops while unpacking (a restart, a deploy, a crash) or when its lock is
 * not renewed in time. Bull then hands the job to a worker again, and the unpacking resumes from its checkpoint.
 * With Bull's default of one stall, a second interruption failed the job outright ("job stalled more than
 * allowable limit"), outside the processor, so nothing told the page: the row stayed "Unpacking…" for ever.
 *
 *  - maxStalledCount: a ZIP survives many restarts during one unpacking.
 *  - lockDuration: two minutes, so a busy unpack (large ZIPs keep the server busy) is not taken for a stalled one
 *    and run twice; after a real stop the job is picked up again within about three minutes.
 *  - When the limit is still reached, UnzipProcessor.onFailed marks the job failed and tells the page and
 *    Admin > Processes, in UNZIP_STALL_WORDS.
 */
export const UNZIP_QUEUE = 'unzip-process';

export const UNZIP_QUEUE_SETTINGS = Object.freeze({
  lockDuration: 120_000,
  stalledInterval: 60_000,
  maxStalledCount: 20,
});

export const UNZIP_QUEUE_OPTIONS = Object.freeze({
  name: UNZIP_QUEUE,
  defaultJobOptions: Object.freeze({ removeOnComplete: true, removeOnFail: true }),
  limiter: Object.freeze({ max: 1000, duration: 60_000 }),
  // Not frozen: Bull fills in its own defaults on this object (_.defaults(opts.settings, ...) in strict mode).
  settings: { ...UNZIP_QUEUE_SETTINGS },
});

/** What the page and Admin > Processes say when the unpacking stopped after too many interruptions. */
export const UNZIP_STALL_WORDS =
  'Unpacking stopped: the upload server restarted too many times while this ZIP was being unpacked. '
  + 'Files already saved stay in the case. To add the rest, upload the ZIP again with "If a file already exists: Skip".';

/** True for Bull's own failure of a job that stalled more often than maxStalledCount allows. */
export function isStallLimit(error: unknown): boolean {
  const message = error instanceof Error ? error.message : typeof error === 'string' ? error : '';
  return /stalled more than allowable limit/i.test(message);
}
