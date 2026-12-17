import { backoffDelayMs } from './s3-retry';

export interface SizeRequestGateOptions {
  /** Requests started per second at most (spacing 1000 / maxPerSecond ms). */
  maxPerSecond: number;
  /** Give up when every new request has been refused for this long. */
  budgetMs: number;
  now: () => number;
  sleep: (ms: number) => Promise<void>;
  random?: () => number;
  /** Called once per new shared pause. */
  onPause?: (info: { pauseMs: number; wave: number; busyMs: number; reason: string; cPath: string }) => void;
}

/**
 * Paces the size requests of one download job and makes them back off together.
 *
 * Spaces answers 503 ("slow down") when a bucket gets more requests than it allows.
 * Every request waits for its turn (at most `maxPerSecond` starts per second). When a
 * request is refused, all requests pause together; the pause grows (equal jitter,
 * 0.5 s doubling, 10 s cap) while Spaces refuses everything, and starts again short once
 * Spaces has accepted any request since the last pause began. Refusals of requests sent
 * before the pause began are the same wave and do not lengthen it. After `budgetMs` of
 * refusals with no accepted request in between, the job fails; from then on every
 * waiting or new request gets that same error, so nothing more is sent.
 */
export class SizeRequestGate {
  private readonly intervalMs: number;
  private readonly random: () => number;
  private nextSlotAt = -Infinity;
  private pausedUntil = -Infinity;
  private lastPauseAt = -Infinity;
  private pauseEpoch = 0;
  private wave = 0;
  private busySince: number | null = null;
  private lastSuccessAt = -Infinity;
  private failed: Error | null = null;

  constructor(private readonly opts: SizeRequestGateOptions) {
    this.intervalMs = 1000 / opts.maxPerSecond;
    this.random = opts.random ?? Math.random;
  }

  /** The error that ended the job, once there is one. */
  get failure(): Error | null {
    return this.failed;
  }

  /** Waits for this request's turn; resolves with its start time, rejects once the job has failed. */
  async acquire(): Promise<number> {
    for (;;) {
      if (this.failed) throw this.failed;
      const epoch = this.pauseEpoch;
      const now = this.opts.now();
      const start = Math.max(now, this.pausedUntil, this.nextSlotAt);
      this.nextSlotAt = start + this.intervalMs;
      if (start > now) await this.opts.sleep(start - now);
      if (this.failed) throw this.failed;
      // A new pause began while this request waited: wait again behind it.
      if (this.pauseEpoch === epoch) return this.opts.now();
    }
  }

  /** Spaces answered a request (a size or a 404): it is not refusing everything. */
  succeeded(_startedAt: number): void {
    this.lastSuccessAt = this.opts.now();
  }

  /**
   * Spaces refused a request (throttling, server error or network drop). Starts or lengthens
   * the shared pause; throws the job's error once refusals have lasted `budgetMs`.
   */
  throttled(startedAt: number, reason: string, cPath: string): void {
    if (this.failed) throw this.failed;
    if (startedAt <= this.lastPauseAt) return; // same wave: the current pause already covers it
    const now = this.opts.now();
    if (this.lastSuccessAt >= this.lastPauseAt) {
      // Spaces accepted a request since the last pause began: a fresh, short pause and budget.
      this.wave = 0;
      this.busySince = null;
    }
    if (this.busySince === null) this.busySince = now;
    const busyMs = now - this.busySince;
    if (busyMs >= this.opts.budgetMs) {
      const err = new Error(
        `Storage busy: Spaces kept refusing size checks for ${Math.round(busyMs / 1000)} s (${reason}, last file "${cPath}")`,
      );
      this.fail(err);
      throw err;
    }
    this.wave++;
    const pauseMs = backoffDelayMs(this.wave, this.random);
    this.pausedUntil = Math.max(this.pausedUntil, now + pauseMs);
    this.lastPauseAt = now;
    this.pauseEpoch++;
    this.opts.onPause?.({ pauseMs, wave: this.wave, busyMs, reason, cPath });
  }

  /** Ends the job: every waiting and later request rejects with `err`. The first error wins. */
  fail(err: Error): void {
    if (!this.failed) this.failed = err;
  }
}
