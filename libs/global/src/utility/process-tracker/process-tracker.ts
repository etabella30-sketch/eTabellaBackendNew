/**
 * Process tracker (plan qa-reports/auto-hyperlink-2026-12-15/PLAN.md, phase A): how a background service reports a run
 * so Admin > Processes can show it, also after the window is closed. One record per run ("ProcessRun"), one row per
 * failed or skipped file ("ProcessRunItem"), written through the et_process_* procedures.
 *
 * - Progress is written at most once every 2 seconds per run; the latest counts are kept and sent with the next write
 *   and always with finish().
 * - Tracking never stops the work: a refused start or a database error gives a run that writes nothing more, and no
 *   method throws.
 * - progress() answers true once someone asked to cancel the run (Admin > Processes, Cancel); the service then stops
 *   after the file it is on and calls finish().
 */

export type ProcessKind = 'upload' | 'conversion' | 'ocr' | 'pagination' | 'hyperlink' | 'batchfile' | 'index' | 'export' | 'download';
export type ProcessFinal = 'done' | 'partial' | 'failed' | 'cancelled';

/** The one DbService method used (lets tests pass a fake). */
export interface ProcessDb {
  executeRef(fun: string, params: Record<string, unknown>): Promise<unknown>;
}

export interface ProcessStart {
  kind: ProcessKind;
  nCaseid: string;
  nSectionid?: string | null;
  nBundleid?: string | null;
  nBundledetailid?: string | null;
  /** What the run covers, as people read it: "DA2 and its folders", "the whole section", "Statement.pdf". */
  cScope?: string | null;
  /** Who started it; left out = automatic. */
  nMasterid?: string | null;
  nTotal?: number;
  /** 'waiting' (queued, the default) or 'running'. */
  cStatus?: 'waiting' | 'running';
  /** True when the service stops after the file it is on once progress() answers true (Admin > Processes, Cancel).
   *  Leave false for a run with its own stop (pagination) or none: Admin > Processes then offers no Cancel. */
  cancellable?: boolean;
}

export interface ProcessCounts {
  done?: number;
  failed?: number;
  skipped?: number;
  /** The file being worked on. */
  current?: string;
  /** Merged into the run's summary (e.g. { nLinks: 120, nAmbiguous: 3 }). */
  summary?: Record<string, unknown>;
}

export interface TrackerOptions {
  /** Least time between two progress writes, ms (default 2000). */
  minIntervalMs?: number;
  now?: () => number;
  log?: (msg: string) => void;
}

/** The status a finished run gets: cancelled if asked; failed if nothing was done and something failed; partial if
 *  some failed; else done. */
export function finalStatus(total: number, done: number, failed: number, cancel: boolean): ProcessFinal {
  if (cancel) return 'cancelled';
  if (failed > 0 && done === 0) return 'failed';
  if (failed > 0) return 'partial';
  return 'done';
}

function firstRow(res: unknown): Record<string, unknown> | null {
  const r = res as { success?: boolean; data?: unknown[][] } | null;
  if (!r || r.success === false) return null;
  const row = r.data?.[0]?.[0];
  return row && typeof row === 'object' ? (row as Record<string, unknown>) : null;
}

export class ProcessRun {
  private total = 0;
  private done = 0;
  private failed = 0;
  private skipped = 0;
  private current = '';
  private summary: Record<string, unknown> | null = null;
  private lastWrite = Number.NEGATIVE_INFINITY;
  private cancel = false;
  private finished: ProcessFinal | null = null;
  private readonly minInterval: number;
  private readonly now: () => number;
  private readonly log: (msg: string) => void;

  constructor(private readonly db: ProcessDb, readonly id: string | null, opts: TrackerOptions = {}, total = 0) {
    this.total = Math.max(0, Math.floor(total));
    this.minInterval = opts.minIntervalMs ?? 2000;
    this.now = opts.now ?? (() => Date.now());
    this.log = opts.log ?? (m => console.warn(m));
    this.lastWrite = this.now();
  }

  /** True once a cancel was asked for (as last read). */
  get cancelRequested(): boolean {
    return this.cancel;
  }

  /** The run started: status running and the number of files (written at once). */
  async running(total?: number): Promise<boolean> {
    if (total !== undefined) this.total = Math.max(0, Math.floor(total));
    return this.write({ cStatus: 'running', ...(total !== undefined ? { nTotal: this.total } : {}) });
  }

  /** Counts so far; written when 2 seconds have passed since the last write. Answers true when a cancel was asked. */
  async progress(c: ProcessCounts): Promise<boolean> {
    this.take(c);
    if (this.now() - this.lastWrite < this.minInterval) return this.cancel;
    await this.write(this.countsParams());
    return this.cancel;
  }

  async itemFailed(nBundledetailid: string | null, cName: string, cReason: string): Promise<void> {
    await this.item(nBundledetailid, cName, 'failed', cReason);
  }

  async itemSkipped(nBundledetailid: string | null, cName: string, cReason: string): Promise<void> {
    await this.item(nBundledetailid, cName, 'skipped', cReason);
  }

  /** The end: last counts, the final status (worked out unless given) and a message. Answers the status. */
  async finish(opts: { status?: ProcessFinal; message?: string; counts?: ProcessCounts } = {}): Promise<ProcessFinal> {
    if (this.finished) return this.finished;
    if (opts.counts) this.take(opts.counts);
    const status = opts.status ?? finalStatus(this.total, this.done, this.failed, this.cancel);
    this.finished = status;
    this.current = '';
    await this.write({ cStatus: status, ...this.countsParams(), ...(opts.message !== undefined ? { cMessage: opts.message } : {}) });
    return status;
  }

  private take(c: ProcessCounts): void {
    if (c.done !== undefined) this.done = c.done;
    if (c.failed !== undefined) this.failed = c.failed;
    if (c.skipped !== undefined) this.skipped = c.skipped;
    if (c.current !== undefined) this.current = c.current;
    if (c.summary) this.summary = { ...(this.summary ?? {}), ...c.summary };
  }

  private countsParams(): Record<string, unknown> {
    const p: Record<string, unknown> = { nDone: this.done, nFailed: this.failed, nSkipped: this.skipped, cCurrent: this.current };
    if (this.summary) {
      p['jSummary'] = this.summary;
      this.summary = null;
    }
    return p;
  }

  private async item(nBundledetailid: string | null, cName: string, cResult: 'failed' | 'skipped', cReason: string): Promise<void> {
    if (!this.id) return;
    try {
      await this.db.executeRef('process_item', { nProcessid: this.id, nBundledetailid, cName, cResult, cReason });
    } catch (e) {
      this.log(`process tracker: item not written (${(e as Error)?.message ?? e})`);
    }
  }

  private async write(params: Record<string, unknown>): Promise<boolean> {
    if (!this.id) return this.cancel;
    this.lastWrite = this.now();
    try {
      const row = firstRow(await this.db.executeRef('process_update', { nProcessid: this.id, ...params }));
      if (row && row['bCancel'] === true) this.cancel = true;
    } catch (e) {
      this.log(`process tracker: progress not written (${(e as Error)?.message ?? e})`);
    }
    return this.cancel;
  }
}

export const ProcessTracker = {
  /** Writes a new run; never throws. A refused or failed start gives a run that writes nothing (id null). */
  async start(db: ProcessDb, s: ProcessStart, opts: TrackerOptions = {}): Promise<ProcessRun> {
    const log = opts.log ?? (m => console.warn(m));
    try {
      const row = firstRow(await db.executeRef('process_start', {
        cKind: s.kind,
        nCaseid: s.nCaseid,
        nSectionid: s.nSectionid ?? null,
        nBundleid: s.nBundleid ?? null,
        nBundledetailid: s.nBundledetailid ?? null,
        cScope: s.cScope ?? null,
        nMasterid: s.nMasterid ?? null,
        nTotal: s.nTotal ?? 0,
        cStatus: s.cStatus ?? 'waiting',
        bCancellable: s.cancellable === true,
      }));
      const id = row && row['msg'] === 1 && typeof row['nProcessid'] === 'string' ? row['nProcessid'] : null;
      if (!id) log(`process tracker: run not started (${String(row?.['value'] ?? 'no answer')})`);
      return new ProcessRun(db, id, opts, s.nTotal ?? 0);
    } catch (e) {
      log(`process tracker: run not started (${(e as Error)?.message ?? e})`);
      return new ProcessRun(db, null, opts);
    }
  },

  /** A run already started elsewhere (e.g. the HTTP route started it, the queue worker continues it). */
  resume(db: ProcessDb, id: string | null, total = 0, opts: TrackerOptions = {}): ProcessRun {
    return new ProcessRun(db, id, opts, total);
  },
};
