import { ProcessDb, ProcessFinal, ProcessTracker, TrackerOptions, finalStatus } from '@app/global/utility/process-tracker/process-tracker';
import { AutolinkWorker } from './autolink-worker';
import type { AutolinkKinds } from './autolink.interface';

/** What the queue carries: ids only. Files and references are read when the run starts. */
export interface AutolinkJob {
  nProcessid: string | null;
  lockOwner: string;
  nCaseid: string;
  nSectionid: string;
  nBundleid?: string | null;
  nBundledetailid?: string | null;
  nMasterid?: string | null;
  /** v2.1: T, E or TE; a job queued before v2.1 has none and links both. */
  cKinds?: AutolinkKinds;
}

export interface AutolinkNotice {
  nCaseid: string;
  nMasterid: string | null;
  ok: boolean;
  message: string;
}

export interface AutolinkRunnerDeps {
  db: ProcessDb;
  newWorker: () => AutolinkWorker;
  lock: { renew(nSectionid: string, owner: string): Promise<void>; release(nSectionid: string, owner: string): Promise<void> };
  notify: (n: AutolinkNotice) => Promise<void>;
  /** Link finders working at the same time (default 2). */
  lanes?: number;
  fileTimeoutMs?: number;
  tracker?: TrackerOptions;
  log?: (msg: string) => void;
}

interface ScopeFile {
  id: string;
  key: string;
  tab?: string | null;
  name?: string | null;
}

const REFS_TIMEOUT_MS = 2 * 60 * 1000;
const FILE_TIMEOUT_MS = 5 * 60 * 1000;

/** The finder's short error (autolink_worker.py), in words for Admin > Processes. */
export function autolinkFailWords(error?: string | null): string {
  const e = String(error ?? '');
  if (e === 'timeout') return 'The file took too long to read.';
  if (e === 'worker stopped') return 'The link finder stopped on this file.';
  if (e.startsWith('download failed')) return 'The file could not be downloaded.';
  if (e.startsWith('missing storage')) return 'File storage is not set up for the link finder.';
  if (e.startsWith('cannot read PDF')) return 'The file could not be read as a PDF.';
  if (e === 'file not found') return 'The file could not be found.';
  return 'The file could not be linked.';
}

const AMBIGUOUS_LISTED = 200;
/** Distinct shared references a run keeps count of (bounded memory; a case has far fewer). */
const AMBIGUOUS_COUNTED = 5000;

/**
 * Shared references (owner decision 1: two or more documents share them, so they are not linked and the report names
 * them) as a link finder reported them for one file: names, trimmed, at most 200.
 */
export function ambiguousRefs(list: unknown): string[] {
  if (!Array.isArray(list)) return [];
  const out: string[] = [];
  for (const a of list) {
    const ref = typeof a === 'string' ? a : (a && typeof a === 'object' ? (a as { ref?: unknown }).ref : null);
    const text = typeof ref === 'string' ? ref.trim() : '';
    if (text) out.push(text);
    if (out.length >= AMBIGUOUS_LISTED) break;
  }
  return out;
}

const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`;

function firstRow(res: unknown): Record<string, any> | null {
  const r = res as { success?: boolean; data?: unknown[][] } | null;
  if (!r || r.success === false || !Array.isArray(r.data) || !Array.isArray(r.data[0])) return null;
  return (r.data[0][0] as Record<string, any>) ?? null;
}

function fileName(f: ScopeFile): string {
  const tab = (f.tab ?? '').trim();
  return tab ? `Tab ${tab}` : (f.name ?? '').trim() || f.id;
}

/**
 * One Auto hyperlink run (plan auto-hyperlink-2026-12-15, phase B): reads the files and the case's references, has the
 * link finders read each PDF, stores each file's links (et_autolink_save replaces that file's earlier auto links in one
 * transaction), and reports to Admin > Processes. A file the finder cannot read, or whose links cannot be saved, keeps
 * its earlier links (P3) and is listed with the reason. Cancel stops after the files in hand. Never throws.
 */
export class AutolinkRunner {
  constructor(private readonly d: AutolinkRunnerDeps) {}

  async run(job: AutolinkJob): Promise<ProcessFinal> {
    const log = this.d.log ?? ((m: string) => console.warn(m));
    const run = ProcessTracker.resume(this.d.db, job.nProcessid, 0, this.d.tracker);
    const workers: AutolinkWorker[] = [];
    let done = 0, failed = 0, skipped = 0, links = 0;
    // the shared references FOUND in the files of this run (not every shared reference of the case), first found first
    const shared = new Set<string>();
    const noteShared = (list: unknown) => {
      for (const ref of ambiguousRefs(list)) if (shared.size < AMBIGUOUS_COUNTED) shared.add(ref);
    };
    let cancel = false;
    let fatal: string | null = null;
    let status: ProcessFinal = 'failed';
    let message = '';

    try {
      let scope: Record<string, any> | null = null;
      try {
        scope = firstRow(await this.d.db.executeRef('autolink_scope', {
          nCaseid: job.nCaseid, nSectionid: job.nSectionid, nBundleid: job.nBundleid ?? null, nBundledetailid: job.nBundledetailid ?? null,
        }));
      } catch (e) {
        log(`auto hyperlink: scope not read (${(e as Error)?.message ?? e})`);
      }
      if (!scope || scope['msg'] !== 1) {
        message = String(scope?.['value'] ?? 'The files to link could not be read.');
        status = await run.finish({ status: 'failed', message });
        return status;
      }
      const files: ScopeFile[] = Array.isArray(scope['jFiles']) ? scope['jFiles'] : [];
      const refs: unknown[] = Array.isArray(scope['jRefs']) ? scope['jRefs'] : [];
      await run.running(files.length);
      if (!files.length) {
        message = 'There was no PDF to link.';
        status = await run.finish({ status: 'done', message, counts: { done: 0 } });
        return status;
      }

      const runId = job.nProcessid ?? job.lockOwner;
      const prepare = async (): Promise<AutolinkWorker> => {
        const w = this.d.newWorker();
        workers.push(w);
        const r = await w.request({ op: 'refs', run: runId, refs, kinds: job.cKinds ?? 'TE' }, REFS_TIMEOUT_MS);
        if (!r || r.ok !== true) throw new Error('refs refused');
        return w;
      };
      const summary = () => ({ nLinks: links, nAmbiguous: shared.size, aAmbiguous: [...shared].slice(0, AMBIGUOUS_LISTED) });

      let next = 0;
      const lane = async () => {
        let w: AutolinkWorker | null = null;
        while (!cancel && !fatal) {
          const i = next++;
          if (i >= files.length) return;
          if (!w || !w.alive) {
            try {
              w = await prepare();
            } catch {
              fatal = 'The link finder could not start.';
              return;
            }
          }
          const f = files[i];
          const name = fileName(f);
          let reply: any;
          try {
            reply = await w.request({ op: 'file', run: runId, id: f.id, key: f.key }, this.d.fileTimeoutMs ?? FILE_TIMEOUT_MS);
          } catch (e) {
            reply = { ok: false, error: (e as Error)?.message };
          }
          if (reply && reply.ok === true) noteShared(reply.shared);
          if (!reply || reply.ok !== true) {
            failed++;
            await run.itemFailed(f.id, name, autolinkFailWords(reply?.error));
          } else if (reply.noText) {
            skipped++;
            await run.itemSkipped(f.id, name, 'No text in this file. Run OCR on it first.');
          } else {
            const added = await this.save(job, f.id, Array.isArray(reply.links) ? reply.links : []);
            if (added === null) {
              failed++;
              await run.itemFailed(f.id, name, 'The links could not be saved.');
            } else {
              done++;
              links += added;
            }
          }
          if (await run.progress({ done, failed, skipped, current: name, summary: summary() })) cancel = true;
          await this.d.lock.renew(job.nSectionid, job.lockOwner);
        }
      };
      const lanes = Math.max(1, Math.min(this.d.lanes ?? 2, files.length));
      await Promise.all(Array.from({ length: lanes }, () => lane()));

      const counts = { done, failed, skipped, summary: summary() };
      const result = `${plural(links, 'link')} in ${plural(done, 'file')}.` + (failed ? ` ${plural(failed, 'file')} failed.` : '');
      if (fatal) {
        message = fatal;
        status = await run.finish({ status: 'failed', message, counts });
      } else if (cancel) {
        message = `Stopped. ${result}`;
        status = await run.finish({ status: 'cancelled', message, counts });
      } else {
        message = result;
        status = await run.finish({ status: finalStatus(files.length, done + skipped, failed, false), message, counts });
      }
      return status;
    } catch (e) {
      log(`auto hyperlink: run stopped (${(e as Error)?.message ?? e})`);
      message = 'Auto hyperlink stopped with an error.';
      status = await run.finish({ status: 'failed', message, counts: { done, failed, skipped } });
      return status;
    } finally {
      await Promise.all(workers.map(w => w.close().catch(() => undefined)));
      await this.d.lock.release(job.nSectionid, job.lockOwner);
      try {
        await this.d.notify({ nCaseid: job.nCaseid, nMasterid: job.nMasterid ?? null, ok: status === 'done' || status === 'partial', message });
      } catch {
        /* a notice that cannot be sent never fails the run */
      }
    }
  }

  /** Stores one file's links; the number stored, or null when the database refused or failed. */
  private async save(job: AutolinkJob, nBundledetailid: string, links: unknown[]): Promise<number | null> {
    try {
      const row = firstRow(await this.d.db.executeRef('autolink_save', {
        nCaseid: job.nCaseid, nBundledetailid, nMasterid: job.nMasterid ?? null, cKinds: job.cKinds ?? 'TE', jLinks: links,
      }));
      return row && row['msg'] === 1 ? Number(row['nAdded']) || 0 : null;
    } catch {
      return null;
    }
  }
}
