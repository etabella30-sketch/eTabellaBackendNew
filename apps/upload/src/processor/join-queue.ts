/**
 * The join queue 'file-specific-merge' (found with BT-7, big tests 2026-12-18).
 *
 * A join job "stalls" when the upload server stops while it puts a file's parts together (a restart, a deploy, a crash).
 * Bull then runs it again: the join starts afresh and removes the earlier try's temporary file (BT-7). With Bull's
 * default of one stall, a second interruption failed the job outside the processor, so nothing told the page: the row
 * stayed "Assembling on the server" for ever.
 *
 *  - maxStalledCount: a join survives many restarts (as BT-1 did for ZIPs). The lock stays Bull's default: the join
 *    reads and writes without blocking the server, so its lock is renewed in time.
 *  - When Bull still gives up, FileMergeProcessor.onJoinFailed tells the page (MERGING-FAILED) and Admin > Processes.
 */
export const JOIN_QUEUE = 'file-specific-merge';

export const JOIN_QUEUE_SETTINGS = Object.freeze({
  maxStalledCount: 10,
});

export const JOIN_QUEUE_OPTIONS = Object.freeze({
  name: JOIN_QUEUE,
  defaultJobOptions: Object.freeze({ removeOnComplete: true, removeOnFail: true }),
  limiter: Object.freeze({ max: 1000, duration: 60_000 }),
  // Not frozen: Bull fills in its own defaults on this object (_.defaults(opts.settings, ...) in strict mode).
  settings: { ...JOIN_QUEUE_SETTINGS },
});

/** What Admin > Processes says when the join stopped after too many interruptions. */
export const JOIN_STALL_WORDS =
  'Putting the file together stopped: the upload server restarted too many times while this file was being put together. '
  + 'Nothing was saved for it. Upload the file again.';

/** What Admin > Processes says when Bull gave up on a join for any other reason. */
export const JOIN_GIVE_UP_WORDS = 'The parts of the file could not be put together. Nothing was saved for it. Upload the file again.';
