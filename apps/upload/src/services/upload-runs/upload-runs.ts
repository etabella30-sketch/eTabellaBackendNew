import {
  ProcessCounts, ProcessDb, ProcessRun, ProcessTracker, TrackerOptions,
} from '@app/global/utility/process-tracker/process-tracker';

/**
 * Upload plan 2026-12-17 (qa-reports/upload-redesign-2026-12-17/PLAN.md, section 6, decision D4): one Admin > Processes
 * run per upload batch (UploadMaster.nUPid), so the user can close the upload page and still follow the server work
 * (receiving -> putting together and checking -> unpacking -> done). Written with the existing process tracker and the
 * et_process_* procedures (kind 'upload' is already allowed): no database change.
 *
 * - The run starts when the page announces the batch (set-upload-status), or with its first complete-upload.
 * - Each file counts once, by its upload identifier: saved (done) or failed (an item with the reason). A ZIP counts
 *   as one file, saved once it is unpacked; its unpacking progress is the run's progress.
 * - The run ends when every file of the batch is saved or failed, or when the page says it has nothing left to send
 *   and every file it sent is handled (files it could not send count as failed).
 * - Progress is written at most every 2 s, with a trailing write for the latest counts; arriving chunks write at most
 *   once a minute so a long single-file transfer is not shown as stalled.
 * - The state of each batch is kept in Redis (`upload-run/<nUPid>`, 7 days) so a restart of the upload app goes on
 *   with the same run.
 * - Nothing here throws or rejects: a database or Redis failure is only logged, the upload goes on.
 */

export const UPLOAD_RUN_TTL_S = 7 * 24 * 3600;
const HEARTBEAT_MS = 60_000;
const MAX_ZIPS_SHOWN = 20;
const MAX_TOTAL = 1_000_000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Calls an UploadRuns hook as a side line of upload work: a throw or a rejection is dropped, so Processes can never
 * fail or hold up an upload route or job.
 */
export function track(hook: () => unknown): void {
  try {
    const p = hook() as { catch?: (f: () => void) => unknown } | undefined;
    if (p && typeof p.catch === 'function') p.catch(() => undefined);
  } catch {
    // Processes never fails an upload
  }
}

export function uploadRunKey(nUPid: string): string {
  return `upload-run/${nUPid}`;
}

/** The reason a ZIP failed (the errors UnzipProcessor throws), as Admin > Processes shows it. */
export function zipFailWords(message?: string | null): string {
  const m = String(message ?? '');
  if (/could not be opened/i.test(m)) return 'The ZIP could not be opened.';
  if (/no supported entries/i.test(m)) return 'The ZIP holds no file that can be uploaded.';
  return 'The ZIP could not be unpacked.';
}

/** Where Redis keeps a batch's state (the RedisDbService methods used; lets tests pass a fake). */
export interface UploadRunStore {
  get(key: string): Promise<string | null | undefined>;
  set(key: string, value: string, ttlSeconds: number): Promise<void>;
}

/** The batch as UploadMaster has it, with the section and folder names for the run's scope. */
export interface UploadBatchInfo {
  nCaseid: string;
  nSectionid: string | null;
  nBundleid: string | null;
  cSection?: string | null;
  cFolder?: string | null;
}

export type UploadBatchLookup = (nUPid: string) => Promise<UploadBatchInfo | null>;

export interface UploadRunsOptions extends TrackerOptions {
  /** UPLOAD_PROCESS_RUNS_ENABLED; default true. */
  enabled?: boolean;
  /** Least time between two writes caused by arriving chunks, ms (default 60 000). */
  heartbeatMs?: number;
  setTimer?: (fn: () => void, ms: number) => unknown;
  clearTimer?: (timer: unknown) => void;
}

/** A file whose complete-upload arrived. */
export interface UploadSentFile {
  identifier: string;
  /** The name people know the file by. */
  name: string;
  nCaseid: string;
  nSectionid?: string | null;
  nBundleid?: string | null;
  nMasterid?: string | null;
  /** Conversion to PDF asked for. */
  convert?: boolean;
  /** OCR asked for. */
  ocr?: boolean;
}

/** The page's totals for the batch (upload-job). */
export interface UploadPageTotals {
  nTotal?: number;
  nComplete?: number;
  nFailed?: number;
}

export interface ZipCounts {
  total: number;
  done: number;
  failed: number;
}

type ZipStep = 'waiting' | 'unpacking' | 'done' | 'failed';

interface ZipState {
  cName: string;
  cState: ZipStep;
  nTotal: number;
  nDone: number;
  nFailed: number;
}

/** What Redis keeps (maps as entry lists: an identifier is client text and never becomes an object key). */
interface Snapshot {
  v: 1;
  id: string | null;
  nUPid: string;
  total: number;
  sent: [string, string][];
  stored: string[];
  failed: [string, string][];
  zips: [string, ZipState][];
  pageDone: boolean;
  pageSent: number;
  pageFailed: number;
  convert: boolean;
  ocr: boolean;
  finished: boolean;
}

interface Batch {
  nUPid: string;
  id: string | null;
  run: ProcessRun;
  total: number;
  sent: Map<string, string>;
  stored: Set<string>;
  failed: Map<string, string>;
  zips: Map<string, ZipState>;
  pageDone: boolean;
  pageSent: number;
  pageFailed: number;
  convert: boolean;
  ocr: boolean;
  finished: boolean;
  lastBeat: number;
  timer: unknown | null;
}

function isUuid(v: unknown): v is string {
  return typeof v === 'string' && UUID.test(v);
}

function count(v: unknown): number {
  const n = Math.floor(Number(v));
  return Number.isFinite(n) && n > 0 ? Math.min(n, MAX_TOTAL) : 0;
}

/** An upload identifier as a map key: client text, so only a non-empty string of sane length. */
function key(identifier: unknown): string | null {
  return typeof identifier === 'string' && identifier.length > 0 && identifier.length <= 500 ? identifier : null;
}

function thousands(n: number): string {
  return String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
}

function files(n: number): string {
  return `${n} ${n === 1 ? 'file' : 'files'}`;
}

function scopeText(total: number | null, info: UploadBatchInfo): string {
  const where = [info.cSection, info.cFolder].map(s => (s ?? '').trim()).filter(Boolean).join(' › ');
  const what = total ? files(total) : 'Files';
  return where ? `${what} to ${where}` : what;
}

export class UploadRuns {
  private readonly batches = new Map<string, Batch>();
  private readonly chains = new Map<string, Promise<void>>();
  private readonly lastLoadTry = new Map<string, number>();
  private readonly enabled: boolean;
  private readonly heartbeat: number;
  private readonly interval: number;
  private readonly now: () => number;
  private readonly log: (msg: string) => void;
  private readonly setTimer: (fn: () => void, ms: number) => unknown;
  private readonly clearTimer: (timer: unknown) => void;
  private readonly trackerOpts: TrackerOptions;

  constructor(
    private readonly db: ProcessDb,
    private readonly store: UploadRunStore,
    private readonly lookup: UploadBatchLookup,
    opts: UploadRunsOptions = {},
  ) {
    this.enabled = opts.enabled !== false;
    this.heartbeat = opts.heartbeatMs ?? HEARTBEAT_MS;
    this.interval = opts.minIntervalMs ?? 2000;
    this.now = opts.now ?? (() => Date.now());
    this.log = opts.log ?? (m => console.warn(m));
    this.setTimer = opts.setTimer ?? ((fn, ms) => {
      const t = setTimeout(fn, ms);
      (t as { unref?: () => void }).unref?.();
      return t;
    });
    this.clearTimer = opts.clearTimer ?? (t => clearTimeout(t as ReturnType<typeof setTimeout>));
    this.trackerOpts = { minIntervalMs: this.interval, now: this.now, log: this.log };
  }

  /** set-upload-status: the page is about to send nTotal files of the batch. */
  batchStarted(nUPid: string, nTotal: number, nMasterid: string): Promise<void> {
    return this.enqueue(nUPid, async () => {
      const total = count(nTotal);
      const b = await this.load(nUPid);
      if (b) {
        if (!b.finished && total > b.total) {
          b.total = total;
          await b.run.running(total);
          await this.save(b);
        }
        return;
      }
      const info = await this.find(nUPid);
      if (info) await this.create(nUPid, info, total, nMasterid, scopeText(total, info));
    });
  }

  /** complete-upload: every part of the file arrived; putting it together and checking it is queued. */
  fileSent(nUPid: string, f: UploadSentFile): Promise<void> {
    return this.enqueue(nUPid, async () => {
      const id = key(f?.identifier);
      if (!id) return;
      let b = await this.load(nUPid);
      if (!b) {
        // an older page that never announced the batch: the run starts with its first file
        const info = (await this.find(nUPid))
          ?? (isUuid(f.nCaseid) ? { nCaseid: f.nCaseid, nSectionid: f.nSectionid ?? null, nBundleid: f.nBundleid ?? null } : null);
        if (!info) return;
        b = await this.create(nUPid, info, 1, f.nMasterid ?? null, scopeText(null, info));
      }
      if (b.finished) return;
      if (!b.sent.has(id)) b.sent.set(id, (f.name ?? '').trim() || id);
      if (f.convert) b.convert = true;
      if (f.ocr) b.ocr = true;
      if (b.sent.size > b.total) {
        b.total = b.sent.size;
        await b.run.running(b.total);
      }
      await this.changed(b);
    });
  }

  /** The file is a document of the case (put together, checked and recorded). */
  fileStored(nUPid: string, identifier: string, name?: string): Promise<void> {
    return this.enqueue(nUPid, async () => {
      const id = key(identifier);
      const b = id ? await this.load(nUPid) : null;
      if (!b || !id || b.finished || b.stored.has(id) || b.failed.has(id)) return;
      if (!b.sent.has(id) && name) b.sent.set(id, name);
      b.stored.add(id);
      await this.changed(b);
    });
  }

  /** The file could not be put together, checked, recorded or unpacked. */
  fileFailed(nUPid: string, identifier: string, reason: string, o: { name?: string; nBundledetailid?: string | null } = {}): Promise<void> {
    return this.enqueue(nUPid, async () => {
      const id = key(identifier);
      const b = id ? await this.load(nUPid) : null;
      if (!b || !id || b.finished) return;
      await this.fail(b, id, reason, o.name, o.nBundledetailid);
      await this.changed(b);
    });
  }

  /** A ZIP was put together and waits to be unpacked. */
  zipQueued(nUPid: string, identifier: string, name?: string): Promise<void> {
    return this.enqueue(nUPid, async () => {
      const id = key(identifier);
      const b = id ? await this.load(nUPid) : null;
      if (!b || !id || b.finished || b.stored.has(id) || b.failed.has(id)) return;
      this.zip(b, id, name).cState = 'waiting';
      await this.changed(b);
    });
  }

  /** Unpacking progress of a ZIP (every ZIP-REPORT, about every 5 s). */
  zipProgress(nUPid: string, identifier: string, c: ZipCounts): Promise<void> {
    return this.enqueue(nUPid, async () => {
      const id = key(identifier);
      const b = id ? await this.load(nUPid) : null;
      if (!b || !id || b.finished || b.stored.has(id) || b.failed.has(id)) return;
      const z = this.zip(b, id);
      z.cState = 'unpacking';
      this.zipCounts(z, c);
      await this.changed(b);
    });
  }

  /** The ZIP is unpacked (ok) or failed for good (after its last attempt). */
  zipFinished(nUPid: string, identifier: string, ok: boolean, reason?: string, c?: ZipCounts): Promise<void> {
    return this.enqueue(nUPid, async () => {
      const id = key(identifier);
      const b = id ? await this.load(nUPid) : null;
      if (!b || !id || b.finished || b.stored.has(id) || b.failed.has(id)) return;
      const z = this.zip(b, id);
      z.cState = ok ? 'done' : 'failed';
      if (c) this.zipCounts(z, c);
      if (ok) b.stored.add(id);
      else await this.fail(b, id, reason || zipFailWords(), z.cName, null);
      await this.changed(b);
    });
  }

  /** upload-job: the page has nothing left to send for the batch (files it could not send count as failed). */
  pageDone(nUPid: string, t: UploadPageTotals): Promise<void> {
    return this.enqueue(nUPid, async () => {
      const b = await this.load(nUPid);
      if (!b || b.finished) return;
      b.pageDone = true;
      b.pageSent = count(t?.nComplete);
      b.pageFailed = count(t?.nFailed);
      if (count(t?.nTotal) > b.total) {
        b.total = count(t?.nTotal);
        await b.run.running(b.total);
      }
      await this.changed(b);
    });
  }

  /** A chunk of the batch arrived: keeps a long transfer from looking stalled (one write a minute at most). */
  touch(nUPid: string): void {
    try {
      if (!this.enabled || !isUuid(nUPid)) return;
      const t = this.now();
      const b = this.batches.get(nUPid);
      if (!b) {
        // after a restart: read the batch back at most once a minute (most chunks belong to no tracked batch)
        if (t - (this.lastLoadTry.get(nUPid) ?? Number.NEGATIVE_INFINITY) < this.heartbeat) return;
        this.lastLoadTry.set(nUPid, t);
        void this.enqueue(nUPid, async () => {
          await this.load(nUPid);
        });
        return;
      }
      if (b.finished || t - b.lastBeat < this.heartbeat) return;
      b.lastBeat = t;
      void this.enqueue(nUPid, async () => {
        if (!b.finished) await b.run.progress(this.counts(b));
      });
    } catch (e) {
      this.log(`upload runs: heartbeat skipped (${(e as Error)?.message ?? e})`);
    }
  }

  /** Resolves when every queued write has been made (tests, shutdown). */
  async idle(): Promise<void> {
    while (this.chains.size) {
      await Promise.all([...this.chains.values()]);
      await Promise.resolve();
    }
  }

  // ---- internals ----------------------------------------------------------------------------------------------

  /** One batch's events run one at a time, in order; an error is logged and never reaches the caller. */
  private enqueue(nUPid: string, op: () => Promise<void>): Promise<void> {
    if (!this.enabled || !isUuid(nUPid)) return Promise.resolve();
    const prev = this.chains.get(nUPid) ?? Promise.resolve();
    const next = prev.then(op).catch(e => this.log(`upload runs: ${nUPid} not updated (${(e as Error)?.message ?? e})`));
    this.chains.set(nUPid, next);
    void next.then(() => {
      if (this.chains.get(nUPid) === next) this.chains.delete(nUPid);
    });
    return next;
  }

  private async find(nUPid: string): Promise<UploadBatchInfo | null> {
    try {
      const info = await this.lookup(nUPid);
      return info && isUuid(info.nCaseid) ? info : null;
    } catch (e) {
      this.log(`upload runs: batch ${nUPid} not read (${(e as Error)?.message ?? e})`);
      return null;
    }
  }

  private async create(nUPid: string, info: UploadBatchInfo, total: number, nMasterid: string | null, cScope: string): Promise<Batch> {
    const run = await ProcessTracker.start(this.db, {
      kind: 'upload', nCaseid: info.nCaseid, nSectionid: isUuid(info.nSectionid) ? info.nSectionid : null,
      nBundleid: isUuid(info.nBundleid) ? info.nBundleid : null, cScope, nMasterid: isUuid(nMasterid) ? nMasterid : null,
      nTotal: total, cStatus: 'running', cancellable: false,
    }, this.trackerOpts);
    const b: Batch = {
      nUPid, id: run.id, run, total, sent: new Map(), stored: new Set(), failed: new Map(), zips: new Map(),
      pageDone: false, pageSent: 0, pageFailed: 0, convert: false, ocr: false, finished: false, lastBeat: this.now(), timer: null,
    };
    this.batches.set(nUPid, b);
    await this.save(b);
    return b;
  }

  /** The batch in memory, else as Redis kept it (after a restart), else null. */
  private async load(nUPid: string): Promise<Batch | null> {
    const have = this.batches.get(nUPid);
    if (have) return have;
    let raw: string | null | undefined;
    try {
      raw = await this.store.get(uploadRunKey(nUPid));
    } catch (e) {
      this.log(`upload runs: batch ${nUPid} state not read (${(e as Error)?.message ?? e})`);
      return null;
    }
    if (typeof raw !== 'string' || !raw) return null;
    try {
      const s = JSON.parse(raw) as Snapshot;
      if (!s || s.v !== 1 || s.nUPid !== nUPid) return null;
      const id = isUuid(s.id) ? s.id : null;
      const total = count(s.total);
      const b: Batch = {
        nUPid, id, run: ProcessTracker.resume(this.db, id, total, this.trackerOpts), total,
        sent: new Map((s.sent ?? []).filter(e => Array.isArray(e) && key(e[0])).map(e => [e[0], String(e[1] ?? e[0])])),
        stored: new Set((s.stored ?? []).filter(k => key(k))),
        failed: new Map((s.failed ?? []).filter(e => Array.isArray(e) && key(e[0])).map(e => [e[0], String(e[1] ?? '')])),
        zips: new Map((s.zips ?? []).filter(e => Array.isArray(e) && key(e[0]) && e[1] && typeof e[1] === 'object').map(e => [e[0], { ...e[1] }])),
        pageDone: s.pageDone === true, pageSent: count(s.pageSent), pageFailed: count(s.pageFailed),
        convert: s.convert === true, ocr: s.ocr === true, finished: s.finished === true, lastBeat: this.now(), timer: null,
      };
      this.batches.set(nUPid, b);
      return b;
    } catch (e) {
      this.log(`upload runs: batch ${nUPid} state not usable (${(e as Error)?.message ?? e})`);
      return null;
    }
  }

  private async save(b: Batch): Promise<void> {
    const s: Snapshot = {
      v: 1, id: b.id, nUPid: b.nUPid, total: b.total, sent: [...b.sent], stored: [...b.stored], failed: [...b.failed],
      zips: [...b.zips], pageDone: b.pageDone, pageSent: b.pageSent, pageFailed: b.pageFailed, convert: b.convert, ocr: b.ocr,
      finished: b.finished,
    };
    try {
      await this.store.set(uploadRunKey(b.nUPid), JSON.stringify(s), UPLOAD_RUN_TTL_S);
    } catch (e) {
      this.log(`upload runs: batch ${b.nUPid} state not saved (${(e as Error)?.message ?? e})`);
    }
  }

  private zip(b: Batch, id: string, name?: string): ZipState {
    let z = b.zips.get(id);
    if (!z) {
      z = { cName: b.sent.get(id) || (name ?? '').trim() || id, cState: 'waiting', nTotal: 0, nDone: 0, nFailed: 0 };
      b.zips.set(id, z);
    }
    return z;
  }

  private zipCounts(z: ZipState, c: ZipCounts): void {
    z.nTotal = count(c?.total);
    z.nDone = Math.min(count(c?.done), z.nTotal || MAX_TOTAL);
    z.nFailed = count(c?.failed);
  }

  private async fail(b: Batch, id: string, reason: string, name: string | undefined, nBundledetailid: string | null | undefined): Promise<void> {
    if (b.stored.has(id) || b.failed.has(id)) return;
    const why = (reason ?? '').trim() || 'The file could not be saved.';
    b.failed.set(id, why);
    const shown = b.sent.get(id) ?? ((name ?? '').trim() || id);
    await b.run.itemFailed(isUuid(nBundledetailid) ? nBundledetailid : null, shown, why);
  }

  /** Every file is saved or failed, or the page is done and every file it sent is handled. */
  private complete(b: Batch): boolean {
    const handled = b.stored.size + b.failed.size;
    if (!b.total && !b.pageDone) return false;
    if (handled >= b.total && b.total > 0) return true;
    return b.pageDone && handled >= Math.max(b.sent.size, b.pageSent);
  }

  private async changed(b: Batch): Promise<void> {
    if (this.complete(b)) {
      await this.finish(b);
      return;
    }
    await b.run.progress(this.counts(b));
    this.scheduleFlush(b);
  }

  /** The latest counts reach the database (and Redis) after the 2 s gap, even with no later event. */
  private scheduleFlush(b: Batch): void {
    if (b.timer) return;
    b.timer = this.setTimer(() => {
      b.timer = null;
      void this.enqueue(b.nUPid, async () => {
        if (b.finished || this.batches.get(b.nUPid) !== b) return;
        await b.run.progress(this.counts(b));
        await this.save(b);
      });
    }, this.interval + 100);
  }

  private async finish(b: Batch): Promise<void> {
    b.finished = true;
    if (b.timer) {
      this.clearTimer(b.timer);
      b.timer = null;
    }
    const counts = this.counts(b);
    counts.current = '';
    await b.run.finish({ counts, message: this.message(b) });
    await this.save(b);
    this.batches.delete(b.nUPid);
    this.lastLoadTry.set(b.nUPid, this.now());
  }

  private counts(b: Batch): ProcessCounts {
    return {
      done: b.stored.size,
      failed: b.failed.size + b.pageFailed,
      current: this.current(b),
      summary: {
        nUPid: b.nUPid, nSent: b.sent.size, bPageDone: b.pageDone, nPageFailed: b.pageFailed, bConvert: b.convert, bOcr: b.ocr,
        jZips: [...b.zips.values()].slice(-MAX_ZIPS_SHOWN),
      },
    };
  }

  private current(b: Batch): string {
    const zips = [...b.zips.values()];
    const unpacking = zips.find(z => z.cState === 'unpacking');
    if (unpacking) return `Unpacking ${unpacking.cName}: ${thousands(unpacking.nDone)} of ${thousands(unpacking.nTotal)}`;
    const waiting = zips.find(z => z.cState === 'waiting');
    if (waiting) return `Waiting to unpack ${waiting.cName}`;
    if (!b.pageDone && b.sent.size < b.total) return `Receiving files: ${b.sent.size} of ${b.total} arrived`;
    return `Saving files: ${b.stored.size} of ${b.total} saved`;
  }

  private message(b: Batch): string {
    const done = b.stored.size;
    const failed = b.failed.size + b.pageFailed;
    const parts: string[] = [];
    if (!failed) parts.push(`${files(done)} saved.`);
    else if (!done) parts.push(`No file saved; ${failed} failed.`);
    else parts.push(`${done} of ${files(done + failed)} saved; ${failed} failed.`);
    if (b.pageFailed) parts.push(`${files(b.pageFailed)} could not be sent from the upload page.`);
    for (const z of b.zips.values()) {
      if (z.cState === 'done') parts.push(`${z.cName}: ${thousands(z.nDone)} of ${thousands(z.nTotal)} entries unpacked.`);
    }
    if (b.convert && b.ocr) parts.push('Conversion to PDF and OCR go on as their own work.');
    else if (b.convert) parts.push('Conversion to PDF goes on as its own work.');
    else if (b.ocr) parts.push('OCR goes on as its own work.');
    return parts.join(' ');
  }
}

