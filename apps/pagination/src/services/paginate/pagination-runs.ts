import { ProcessDb, ProcessRun, ProcessTracker, TrackerOptions } from '@app/global/utility/process-tracker/process-tracker';

/** One file of a pagination job (the jsonData rows of et_pagination_*): only what the run report needs. */
export interface PaginationFile {
  nID?: string;
  cTab?: string | null;
  cPath?: string | null;
}

export interface PaginationRunStart {
  nPtaskid: string;
  nCaseid: string;
  nSectionid?: string | null;
  nBundleid?: string | null;
  nMasterid?: string | null;
  total: number;
}

const FAIL_WORDS: Readonly<Record<string, string>> = {
  'no-tab': 'The file has no tab.',
  'download-failed': 'The file could not be downloaded.',
  'download-empty': 'The file is empty.',
  'stamp-failed': 'The page numbers could not be stamped.',
  'upload-failed': 'The paginated file could not be saved.',
  'no-fit': 'A reference does not fit on its pages, even wrapped and at the smallest size. Review the settings.',
  'exhibit-failed': 'Its exhibit number could not be read.',
};

/** The reason a file failed (PAGINATION_FAIL codes), as Admin > Processes shows it. */
export function paginationFailWords(code?: string | null): string {
  return (code && FAIL_WORDS[code]) || 'Pagination failed.';
}

function fileName(f: PaginationFile): string {
  const tab = (f.cTab ?? '').trim();
  if (tab) return `Tab ${tab}`;
  const path = (f.cPath ?? '').trim();
  return path ? path.split('/').pop() || path : '';
}

interface Entry {
  run: ProcessRun;
  total: number;
  done: number;
  failed: number;
}

/**
 * Admin > Processes for pagination (plan auto-hyperlink-2026-12-15, phase A): one run per pagination task (nPtaskid),
 * also for a task merged into a running one of the same case (its files carry nNPtaskid). Pagination keeps its own
 * Stop on the Documents page, so these runs are not cancellable from Admin > Processes.
 * Nothing here can stop pagination: the tracker never throws and a database error is only logged.
 */
export class PaginationRuns {
  private readonly runs = new Map<string, Entry>();
  private readonly starting = new Map<string, Promise<void>>();

  constructor(private readonly db: ProcessDb, private readonly opts: TrackerOptions = {}) {}

  /** Open runs (for tests and logs). */
  get size(): number {
    return this.runs.size;
  }

  async begin(s: PaginationRunStart): Promise<void> {
    if (!s.nPtaskid || this.runs.has(s.nPtaskid) || this.starting.has(s.nPtaskid)) return this.starting.get(s.nPtaskid);
    const total = Math.max(0, Math.floor(Number(s.total) || 0));
    const p = ProcessTracker.start(this.db, {
      kind: 'pagination', nCaseid: s.nCaseid, nSectionid: s.nSectionid ?? null, nBundleid: s.nBundleid ?? null,
      nMasterid: s.nMasterid ?? null, nTotal: total, cStatus: 'running', cancellable: false,
    }, this.opts).then(run => {
      this.runs.set(s.nPtaskid, { run, total, done: 0, failed: 0 });
    }).finally(() => this.starting.delete(s.nPtaskid));
    this.starting.set(s.nPtaskid, p);
    return p;
  }

  /** One file handled: 'C' paginated, 'F' failed (with the PAGINATION_FAIL code). Finishes the run after its last file. */
  async file(nPtaskid: string, flag: string, f: PaginationFile, failCode?: string | null): Promise<void> {
    await this.starting.get(nPtaskid);
    const e = this.runs.get(nPtaskid);
    if (!e) return;
    const name = fileName(f);
    if (flag === 'F') {
      e.failed++;
      await e.run.itemFailed(f.nID ?? null, name, paginationFailWords(failCode));
    } else {
      e.done++;
    }
    if (e.done + e.failed >= e.total) {
      this.runs.delete(nPtaskid);
      await e.run.finish({ counts: { done: e.done, failed: e.failed } });
      return;
    }
    await e.run.progress({ done: e.done, failed: e.failed, current: name });
  }

  /** Stopped with the Documents page Stop. */
  async stopped(nPtaskid: string): Promise<void> {
    await this.end(nPtaskid, 'cancelled', 'Stopped.');
  }

  /** Stopped by an error before every file was handled. */
  async failed(nPtaskid: string, message: string): Promise<void> {
    await this.end(nPtaskid, 'failed', message);
  }

  private async end(nPtaskid: string, status: 'cancelled' | 'failed', message: string): Promise<void> {
    await this.starting.get(nPtaskid);
    const e = this.runs.get(nPtaskid);
    if (!e) return;
    this.runs.delete(nPtaskid);
    await e.run.finish({ status, message, counts: { done: e.done, failed: e.failed } });
  }
}
