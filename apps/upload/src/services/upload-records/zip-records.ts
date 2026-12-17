import { createHash, Hash } from 'crypto';
import { Transform, TransformCallback } from 'stream';
import { ZipStopped } from '../zip/zip-limits';
import { AuditEvent, SavedDocument, StoredFileRecord, UploadRecordsService } from './upload-records.service';

/** Code of the ZIP stop when its upload was cancelled (Cancel remaining upload). */
export const UPLOAD_CANCELLED = 'UPLOAD_CANCELLED';
/** How often (ms) a running ZIP asks whether its unpacking was cancelled. */
export const CANCEL_CHECK_EVERY_MS = 3000;
/** Records kept in memory before they are written (one call each for up to 5,000). */
const FLUSH_AT = 1000;

/** The stop of an unpacking whose upload was cancelled: handled like a ZIP over a limit (saved entries stay). */
export function unpackCancelledStop(): ZipStopped {
  return new ZipStopped(UPLOAD_CANCELLED as any, 'Unpacking stopped: the upload was cancelled.');
}

/**
 * A pass-through stage that hashes and counts what goes to the disk, so an entry's SHA-256 is known when it is written
 * (never by reading the file again).
 */
export class EntryHash {
  private readonly hash: Hash = createHash('sha256');
  private count = 0;
  private digest: string | null = null;
  readonly stream: Transform;

  constructor() {
    this.stream = new Transform({
      transform: (chunk: Buffer, _encoding: BufferEncoding, done: TransformCallback) => {
        this.hash.update(chunk);
        this.count += chunk.length;
        done(null, chunk);
      },
    });
  }

  /** Size and SHA-256 of all that passed (call once the write finished). */
  result(): { bytes: number; sha256: string } {
    this.digest ??= this.hash.digest('hex');
    return { bytes: this.count, sha256: this.digest };
  }
}

interface ZipJob {
  nCaseid?: string;
  nUPid?: string;
  nUDid?: string;
  nUserid?: string;
  nJobid?: string;
}

interface ZipOutcome {
  rejected: { path: string; code: string; message: string }[];
  failures: { path: string; code: string; message: string }[];
  /** ZIP duplicates (2026-12-17e): files left out because a document of that name was already in their folder. */
  skipped?: { path: string }[];
  progress(): { total: number; completed: number; failed: number; pending: number };
}

/**
 * The upload records of one ZIP being unpacked (upload records 2026-12-17; UPLOAD_RECORDS_ENABLED). Inactive (every
 * method does nothing) when the records are off or the ZIP has no batch. Never throws.
 */
export class ZipRecords {
  private events: AuditEvent[] = [];
  private files: StoredFileRecord[] = [];
  /** Saved entries for the after-saved listeners: told in finish(), once the entries' final status is written. */
  private saved: SavedDocument[] = [];
  /** The stored-file writes started so far: the saved entries are told only once these are done (load file, 17c). */
  private storedWrites: Promise<unknown>[] = [];
  private lastCheck = 0;
  private cancelled = false;
  private readonly ref: { nCaseid: string; nUPid: string } | null;
  private readonly who: { nMasterid: string | null; cSource: 'upload-app' };

  constructor(private readonly records: UploadRecordsService | undefined, private readonly job: ZipJob) {
    this.ref = records?.enabled && job?.nCaseid && job?.nUPid ? { nCaseid: job.nCaseid, nUPid: job.nUPid } : null;
    this.who = { nMasterid: job?.nUserid ?? null, cSource: 'upload-app' };
  }

  get active(): boolean {
    return !!this.ref;
  }

  /**
   * True once the ZIP's unpacking was cancelled (asked at most every `everyMs`; once true it stays true). False when
   * inactive or when it cannot be read.
   */
  async isCancelled(everyMs: number = CANCEL_CHECK_EVERY_MS): Promise<boolean> {
    if (!this.ref || !this.job.nUDid || this.cancelled) return this.cancelled;
    const now = Date.now();
    if (this.lastCheck && now - this.lastCheck < everyMs) return false;
    this.lastCheck = now;
    try {
      this.cancelled = (await this.records!.unpackCancelled(this.job.nUDid)) === true;
    } catch {
      this.cancelled = false;
    }
    return this.cancelled;
  }

  /**
   * An entry is stored: its stored file(s), an audit row, and the after-saved listeners (load file). `item` is the
   * entry's row (nBundledetailid, path inside the ZIP, cSavepath, _zipHash from the write, _zipConverted from conversion).
   */
  entrySaved(item: any, extractionPath: string, converttype: string | null | undefined): void {
    if (!this.ref) return;
    const nUDid = this.job.nUDid ?? null;
    const nBundledetailid = item?.nBundledetailid ?? null;
    const converted = item?._zipConverted;
    const nativeStored = !(converttype === 'C' && converted);
    if (nativeStored && item?._zipHash) {
      this.files.push({ nUDid, nBundledetailid, cRole: 'zipentry', cPath: extractionPath, nBytes: item._zipHash.bytes, cSha256: item._zipHash.sha256 });
    }
    if (converted && typeof item?.cSavepath === 'string') {
      this.files.push({
        nUDid, nBundledetailid: item.nNewBundledetailid ?? nBundledetailid, cRole: 'converted', cPath: item.cSavepath,
        nBytes: converted.bytes, cSha256: converted.sha256,
      });
    }
    const cPath = nativeStored ? extractionPath : item?.cSavepath ?? extractionPath;
    this.events.push({ cAction: 'uploaded', nUDid, nBundledetailid, jDetails: { step: 'saved', cPath, cEntryPath: item?.path,
      ...(item?.cDuplicate === 'kept' ? { cDuplicate: 'kept' } : {}) } });
    if (nBundledetailid) {
      this.saved.push({ ...this.ref, nUDid, nBundledetailid, nMasterid: this.who.nMasterid, cPath, cEntryPath: item?.path ?? null });
    }
    if (this.events.length + this.files.length >= FLUSH_AT) this.flush();
  }

  /** Writes what is kept (in the background). */
  flush(): void {
    if (!this.ref) return;
    const records = this.records!;
    const ref = this.ref;
    const files = this.files.splice(0);
    const events = this.events.splice(0);
    if (files.length) {
      let done!: () => void;
      this.storedWrites.push(new Promise<void>((resolve) => (done = resolve)));
      records.later('zip stored files', () => Promise.resolve().then(() => records.stored(ref, files)).finally(() => done()));
    }
    if (events.length) records.later('zip audit', () => records.audit(ref, events, this.who));
  }

  /** The ZIP is done (or stopped): refused / failed entries and the outcome are audited, and everything is written. */
  finish(zip: ZipOutcome, stop?: ZipStopped | null): void {
    if (!this.ref) return;
    const nUDid = this.job.nUDid ?? null;
    const refused = new Set(zip.rejected.map((r) => `${r.path}\u0000${r.code}`));
    for (const failure of zip.failures) {
      const wasRefused = refused.has(`${failure.path}\u0000${failure.code}`);
      this.events.push({
        cAction: wasRefused ? 'skipped' : 'failed', nUDid,
        jDetails: { step: 'zip_entry', cEntryPath: failure.path, code: failure.code, cReason: String(failure.message ?? '').slice(0, 1000) },
      });
    }
    const skipped = zip.skipped ?? [];
    for (const s of skipped) {
      this.events.push({
        cAction: 'skipped', nUDid,
        jDetails: { step: 'zip_entry', cEntryPath: s.path, code: 'exists', cReason: 'A document with this name is already in that folder.' },
      });
    }
    const { total, completed } = zip.progress();
    const counts = { nTotal: total, nSaved: completed - skipped.length, ...(skipped.length ? { nSkipped: skipped.length } : {}), nFailed: zip.failures.length, nRefused: zip.rejected.length };
    if (!stop) {
      this.events.push({ cAction: 'uploaded', nUDid, jDetails: { step: 'unpacked', nJobid: this.job.nJobid, ...counts } });
    } else {
      this.events.push({
        cAction: String(stop.code) === UPLOAD_CANCELLED ? 'cancelled' : 'failed', nUDid,
        jDetails: { step: 'unpack_stopped', nJobid: this.job.nJobid, code: stop.code, cReason: stop.message, ...counts },
      });
    }
    this.flush();
    const records = this.records!;
    const saved = this.saved.splice(0);
    if (saved.length) {
      // After the stored files of the ZIP are written: a load file's details are recorded against them (17c applied).
      const written = Promise.all(this.storedWrites.splice(0));
      records.later('zip entries saved', async () => {
        await written;
        for (const document of saved) await records.afterSaved(document);
      });
    }
  }
}
