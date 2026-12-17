import { Injectable } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { LogService } from '@app/global/utility/log/log.service';
import { DAY_MS, partsRetentionDays } from '../../utility/upload-parts';

/**
 * Upload redesign 2026-12-17 (PLAN sections 5, 6, 9 G1 / G4 / G9; migrations 2026-12-17a, b and d): the upload app's
 * writer of the upload records.
 *
 * Everything here is behind UPLOAD_RECORDS_ENABLED, off unless it is "true": production does not have the procedures
 * yet. Off, no method asks anything of the database or Redis. On, a record that cannot be written is logged as a warning
 * (`upload/records`) and never thrown: a record never fails or holds up an upload. Writes that happen on the way of an
 * upload are started with later(), not awaited by the upload.
 */

const LOG = 'upload/records';
/** Redis `upload-record/<identifier>`: the case, batch and upload file of an identifier (for the cleaner's expiry). */
export const UPLOAD_RECORD_PREFIX = 'upload-record/';
/** Most events / stored files one call of et_upload_audit_add / et_upload_stored_add takes. */
export const RECORDS_PER_CALL = 5000;
/** Most upload files one call of et_upload_mark_ended takes. */
export const ENDED_PER_CALL = 20000;

/** The actions et_upload_audit_add accepts (migration 2026-12-17a). */
export type AuditAction =
  | 'uploaded' | 'paused' | 'resumed' | 'cancelled' | 'expired' | 'failed' | 'retried' | 'skipped' | 'replaced'
  | 'kept_both' | 'loadfile_added' | 'match_confirmed' | 'match_chosen' | 'match_rejected' | 'import_confirmed'
  | 'details_applied' | 'checksum_mismatch';

/** The sources et_upload_audit_add accepts; 'upload-app' and 'cleaner' may write without a person. */
export type AuditSource = 'upload-page' | 'processes' | 'upload-app' | 'cleaner' | 'coreapi';

export interface AuditEvent {
  cAction: AuditAction;
  nUDid?: string | null;
  nBundledetailid?: string | null;
  jDetails?: Record<string, unknown>;
}

export type StoredRole = 'document' | 'zip' | 'zipentry' | 'converted';

export interface StoredFileRecord {
  nUDid?: string | null;
  nBundledetailid?: string | null;
  cRole: StoredRole;
  /** Storage key, as BundleDetail."cPath" (`doc/case<id>/...`). */
  cPath: string;
  cVersion?: string | null;
  nBytes: number;
  cSha256: string;
}

export interface UploadRef {
  nCaseid: string;
  nUPid: string;
  nUDid?: string | null;
}

export interface MarkEndedRequest {
  cEnd: 'cancelled' | 'expired';
  nCaseid: string;
  nUPid: string;
  /** The person cancelling; absent for an expiry (the cleaner). */
  nMasterid?: string | null;
  cSource: 'upload-page' | 'processes' | 'cleaner';
  cReason?: string | null;
  jUDids: string[];
}

/** A document of a batch, just saved (normal file or ZIP entry). */
export interface SavedDocument {
  nCaseid: string;
  nUPid: string;
  /** The upload file: the file itself, or the ZIP it came from. */
  nUDid: string | null;
  nBundledetailid: string;
  /** Who uploaded it (the batch's person). */
  nMasterid: string | null;
  cPath: string;
  /** For a ZIP entry: its path inside the ZIP. */
  cEntryPath?: string | null;
}

export type MarkEndedAnswer =
  | { ok: true; nMarked: number; nSaved: number; nAlready: number; nOther: number }
  | { ok: false; refusal?: string; error?: string };

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** UPLOAD_RECORDS_ENABLED: on only for "true" (any case); unset or anything else is off. */
export function recordsEnabled(raw: unknown): boolean {
  return raw === true || (typeof raw === 'string' && raw.trim().toLowerCase() === 'true');
}

/** The first row a `(json, refcursor)` procedure answered, or null. */
export function firstRefRow(res: any): any | null {
  return res?.success ? res.data?.[0]?.[0] ?? null : null;
}

function reasonOf(res: any): string {
  const row = firstRefRow(res);
  if (row) return String(row.value ?? 'refused');
  const error = res?.error;
  return String(error?.message ?? error ?? 'no answer');
}

function chunks<T>(list: readonly T[], size: number): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < list.length; i += size) out.push(list.slice(i, i + size));
  return out;
}

@Injectable()
export class UploadRecordsService {
  readonly enabled: boolean;
  private readonly pending = new Set<Promise<unknown>>();
  private readonly savedListeners: ((saved: SavedDocument) => Promise<unknown>)[] = [];

  constructor(
    private readonly config: ConfigService,
    private readonly db: DbService,
    private readonly redis: RedisDbService,
    private readonly logService: LogService,
  ) {
    this.enabled = recordsEnabled(this.config.get('UPLOAD_RECORDS_ENABLED'));
  }

  /** Starts `work` without waiting for it; it never throws (a failure is a warning). Nothing at all when off. */
  later(what: string, work: () => Promise<unknown>): void {
    if (!this.enabled) return;
    const run: Promise<unknown> = Promise.resolve()
      .then(work)
      .catch((error) => this.warn(`${what}: ${error?.message ?? error}`))
      .finally(() => this.pending.delete(run));
    this.pending.add(run);
  }

  /** Waits for every record started with later() (tests, shutdown). */
  async flush(): Promise<void> {
    while (this.pending.size) await Promise.allSettled([...this.pending]);
  }

  /** et_upload_audit_add, up to 5,000 events a call. True when every event was recorded. */
  async audit(ref: { nCaseid: string; nUPid?: string | null }, events: AuditEvent[],
    who: { nMasterid?: string | null; cSource: AuditSource }): Promise<boolean> {
    if (!this.enabled || !events?.length) return false;
    let all = true;
    for (const part of chunks(events, RECORDS_PER_CALL)) {
      const jEvents = part.map((e) => ({
        cAction: e.cAction, nUDid: e.nUDid ?? null, nBundledetailid: e.nBundledetailid ?? null, jDetails: e.jDetails ?? {},
      }));
      try {
        const res = await this.db.executeRef('upload_audit_add', {
          nCaseid: ref.nCaseid, nUPid: ref.nUPid ?? null, nMasterid: who.nMasterid ?? null, cSource: who.cSource, jEvents,
        });
        if (firstRefRow(res)?.msg !== 1) {
          all = false;
          this.warn(`audit not recorded (${part.length} event(s), ${part[0].cAction}): ${reasonOf(res)}`);
        }
      } catch (error) {
        all = false;
        this.warn(`audit not recorded (${part.length} event(s), ${part[0].cAction}): ${error?.message ?? error}`);
      }
    }
    return all;
  }

  /**
   * et_upload_stored_add, up to 5,000 files a call. True when all were recorded (or were already, identically). A file
   * already recorded with another checksum, size or document is an integrity alarm: logged as 'checksum_mismatch'.
   */
  async stored(ref: { nCaseid: string; nUPid: string }, files: StoredFileRecord[]): Promise<boolean> {
    if (!this.enabled || !files?.length) return false;
    let all = true;
    for (const part of chunks(files, RECORDS_PER_CALL)) {
      const jFiles = part.map((f) => ({
        nUDid: f.nUDid ?? null, nBundledetailid: f.nBundledetailid ?? null, cRole: f.cRole, cPath: f.cPath,
        cVersion: f.cVersion ?? null, nBytes: f.nBytes, cSha256: f.cSha256,
      }));
      try {
        const res = await this.db.executeRef('upload_stored_add', { nCaseid: ref.nCaseid, nUPid: ref.nUPid, jFiles });
        if (firstRefRow(res)?.msg === 1) continue;
        all = false;
        const reason = reasonOf(res);
        this.warn(`stored files not recorded (${part.length}): ${reason}`);
        if (/different checksum/i.test(reason)) {
          await this.audit(ref, part.map((f) => ({
            cAction: 'checksum_mismatch' as const, nUDid: f.nUDid ?? null, nBundledetailid: f.nBundledetailid ?? null,
            jDetails: { cPath: f.cPath, cVersion: f.cVersion ?? null, nBytes: f.nBytes, cSha256: f.cSha256, cRole: f.cRole, cReason: reason.slice(0, 1000) },
          })), { cSource: 'upload-app' });
        }
      } catch (error) {
        all = false;
        this.warn(`stored files not recorded (${part.length}): ${error?.message ?? error}`);
      }
    }
    return all;
  }

  /**
   * et_upload_mark_ended, up to 20,000 upload files a call, counts added up. A refusal (msg -1) is answered as
   * `refusal`, a failed call as `error`; nothing is thrown. Off: `{ ok: false, error: 'off' }`.
   */
  async markEnded(req: MarkEndedRequest): Promise<MarkEndedAnswer> {
    if (!this.enabled) return { ok: false, error: 'off' };
    const total = { nMarked: 0, nSaved: 0, nAlready: 0, nOther: 0 };
    for (const part of chunks(req.jUDids, ENDED_PER_CALL)) {
      let res: any;
      try {
        res = await this.db.executeRef('upload_mark_ended', {
          cEnd: req.cEnd, nCaseid: req.nCaseid, nUPid: req.nUPid, nMasterid: req.nMasterid ?? null,
          cSource: req.cSource, cReason: req.cReason ?? null, jUDids: part,
        });
      } catch (error) {
        return { ok: false, error: String(error?.message ?? error) };
      }
      const row = firstRefRow(res);
      if (!row) return { ok: false, error: reasonOf(res) };
      if (row.msg !== 1) return { ok: false, refusal: String(row.value ?? 'refused') };
      for (const key of Object.keys(total) as (keyof typeof total)[]) total[key] += Number(row[key]) || 0;
    }
    return { ok: true, ...total };
  }

  /**
   * The cleaner removed the parts of these uploads: their upload files are marked expired (et_upload_mark_ended, source
   * 'cleaner', no person), one call per batch. An identifier whose upload file is not known (opened before the switch,
   * or by a page that did not name it) is logged and left. Answers how many were marked.
   */
  async markExpired(identifiers: string[]): Promise<number> {
    if (!this.enabled || !identifiers?.length) return 0;
    const batches = new Map<string, { nCaseid: string; nUPid: string; jUDids: string[] }>();
    let unknown = 0;
    for (const identifier of identifiers) {
      const ref = await this.recall(identifier);
      if (!ref?.nUDid) { unknown++; continue; }
      const key = `${ref.nCaseid}/${ref.nUPid}`;
      const batch = batches.get(key) ?? { nCaseid: ref.nCaseid, nUPid: ref.nUPid, jUDids: [] };
      if (!batch.jUDids.includes(ref.nUDid)) batch.jUDids.push(ref.nUDid);
      batches.set(key, batch);
    }
    let marked = 0;
    for (const batch of batches.values()) {
      const answer = await this.markEnded({
        cEnd: 'expired', nCaseid: batch.nCaseid, nUPid: batch.nUPid, nMasterid: null, cSource: 'cleaner',
        cReason: 'No part arrived for the retention period; the temporary parts were removed.', jUDids: batch.jUDids,
      });
      if (answer.ok === true) marked += answer.nMarked;
      else this.warn(`batch ${batch.nUPid}: ${batch.jUDids.length} upload file(s) not marked expired: ${answer.refusal ?? answer.error}`);
    }
    if (unknown) this.info(`${unknown} upload(s) not marked expired: their upload file is not known`);
    return marked;
  }

  /** Remembers the case, batch and upload file of `identifier` for longer than its parts are kept (cleaner expiry). */
  async remember(identifier: string, ref: UploadRef): Promise<void> {
    if (!this.enabled) return;
    const ttl = (partsRetentionDays(this.config.get('UPLOAD_PARTS_RETENTION_DAYS')) + 2) * (DAY_MS / 1000);
    try {
      await this.redis.setValue(`${UPLOAD_RECORD_PREFIX}${identifier}`,
        JSON.stringify({ c: ref.nCaseid, up: ref.nUPid, ud: ref.nUDid ?? null }), ttl);
    } catch (error) {
      this.warn(`could not remember the upload file of ${identifier}: ${error?.message ?? error}`);
    }
  }

  /** What remember() kept for `identifier`, or null (off, unknown, unreadable). */
  async recall(identifier: string): Promise<UploadRef | null> {
    if (!this.enabled) return null;
    try {
      const raw = await this.redis.getValue(`${UPLOAD_RECORD_PREFIX}${identifier}`);
      if (typeof raw !== 'string') return null;
      const value = JSON.parse(raw);
      if (!UUID_RE.test(value?.c) || !UUID_RE.test(value?.up)) return null;
      return { nCaseid: value.c, nUPid: value.up, nUDid: UUID_RE.test(value?.ud) ? value.ud : null };
    } catch (error) {
      this.warn(`could not read the upload file of ${identifier}: ${error?.message ?? error}`);
      return null;
    }
  }

  /** 'X' (cancelled) or 'E' (expired) when the upload file was ended; null otherwise, when off or when it cannot be read. */
  async endedStatus(nUDid: unknown): Promise<'X' | 'E' | null> {
    if (!this.enabled || typeof nUDid !== 'string' || !UUID_RE.test(nUDid)) return null;
    try {
      const res = await this.db.rowQuery('SELECT ud."cStatus" FROM "UploadDetail" ud WHERE ud."nUDid" = $1::uuid', [nUDid]);
      const status = res?.success ? res.data?.[0]?.cStatus : null;
      return status === 'X' || status === 'E' ? status : null;
    } catch (error) {
      this.warn(`could not read the status of upload file ${nUDid}: ${error?.message ?? error}`);
      return null;
    }
  }

  /** Something to do once a document of a batch is saved (the load file's details are applied, for one). */
  onSaved(listener: (saved: SavedDocument) => Promise<unknown>): void {
    this.savedListeners.push(listener);
  }

  /** A document of a batch was saved: every listener runs in turn; one that fails is a warning. Nothing when off. */
  async afterSaved(saved: SavedDocument): Promise<void> {
    if (!this.enabled) return;
    for (const listener of this.savedListeners) {
      try {
        await listener(saved);
      } catch (error) {
        this.warn(`after document ${saved?.nBundledetailid} was saved: ${error?.message ?? error}`);
      }
    }
  }

  /**
   * True when the unpacking of this ZIP (its upload file) was cancelled: Cancel remaining upload wrote a 'cancelled'
   * audit row with step 'unpacking' for it. False when off, not known or not readable (unpacking then carries on).
   */
  async unpackCancelled(nUDid: unknown): Promise<boolean> {
    if (!this.enabled || typeof nUDid !== 'string' || !UUID_RE.test(nUDid)) return false;
    try {
      const res = await this.db.rowQuery(`SELECT EXISTS (SELECT 1 FROM "UploadAudit" a
         WHERE a."nUDid" = $1::uuid AND a."cAction" = 'cancelled' AND a."jDetails" ->> 'step' = 'unpacking') AS "bCancelled"`, [nUDid]);
      return res?.success === true && res.data?.[0]?.bCancelled === true;
    } catch (error) {
      this.warn(`could not read whether the unpacking of ${nUDid} was cancelled: ${error?.message ?? error}`);
      return false;
    }
  }

  /** The case of a batch (UploadMaster), or null (off, unknown, not a uuid, unreadable). */
  async caseOfBatch(nUPid: unknown): Promise<string | null> {
    if (!this.enabled || typeof nUPid !== 'string' || !UUID_RE.test(nUPid)) return null;
    try {
      const res = await this.db.rowQuery('SELECT um."nCaseid" FROM "UploadMaster" um WHERE um."nUPid" = $1::uuid', [nUPid]);
      const nCaseid = res?.success ? res.data?.[0]?.nCaseid : null;
      return typeof nCaseid === 'string' && UUID_RE.test(nCaseid) ? nCaseid : null;
    } catch (error) {
      this.warn(`could not read the case of batch ${nUPid}: ${error?.message ?? error}`);
      return null;
    }
  }

  warn(message: string): void {
    try {
      this.logService.warn(message, LOG);
    } catch {
      // logging must not fail an upload either
    }
  }

  info(message: string): void {
    try {
      this.logService.info(message, LOG);
    } catch {
      // logging must not fail an upload either
    }
  }
}
