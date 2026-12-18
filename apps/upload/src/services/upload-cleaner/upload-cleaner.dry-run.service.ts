import { Injectable, OnModuleDestroy, OnModuleInit } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { promises as fsPromises } from 'fs';
import * as path from 'path';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { LogService } from '@app/global/utility/log/log.service';
import { DAY_MS } from '../../utility/upload-parts';
import { UPLOAD_RECORD_PREFIX } from '../upload-records/upload-records.service';
import {
  CleanerCandidate, CleanerMode, SWEEP_EVERY_MS, UploadCleanerService, UploadCleanerSurvey, cleanerMode,
} from './upload-cleaner.service';

const LOG = 'upload/cleaner';
/** Where the latest dry-run report is kept (relative to the app's working directory, beside the app's other logs). */
export const DRY_RUN_REPORT_FILE = path.join('logs', 'upload-cleaner', 'dry-run-latest.json');
/** Most uploads listed one by one in a report (the numbers always count every one). */
export const DRY_RUN_LIST_CAP = 200;
/** Most upload files read per database call. */
const UPLOAD_FILES_PER_READ = 1000;
/**
 * The one database statement of the dry run, read-only ($1 = upload file ids): each upload file's batch, case, name,
 * status and document. No procedure (et_upload_mark_ended both finds and marks), no lock, no write.
 */
export const DRY_RUN_UPLOAD_FILES_SQL = `SELECT ud."nUDid"::text AS "nUDid", ud."nUPid"::text AS "nUPid", ud."cName", ud."cStatus",
  ud."nBundledetailid"::text AS "nBundledetailid", um."nCaseid"::text AS "nCaseid"
FROM "UploadDetail" ud
LEFT JOIN "UploadMaster" um ON um."nUPid" = ud."nUPid"
WHERE ud."nUDid" = ANY($1::uuid[])`;
/** UploadDetail statuses of a saved upload file (migration 2026-12-17d): C saved, V not verified, CF / OF conversion / OCR failed. */
const SAVED_STATUSES = new Set(['C', 'V', 'CF', 'OF']);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** The page's identifier is `<file name>_<random uuid>`; a venue's is a bare uuid (no file name in it). */
const NAMED_IDENTIFIER_RE = /^(.+)_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** One upload the cleaner would remove the parts of. */
export interface DryRunUpload {
  identifier: string;
  /** Case, batch and upload file: from UploadDetail, else from Redis `upload-record/<identifier>`; null when not known. */
  nCaseid: string | null;
  nUPid: string | null;
  nUDid: string | null;
  /** UploadDetail."cName", else the name in the identifier; null for a venue upload. */
  cFileName: string | null;
  /** UploadDetail."cStatus" (F not finished, X cancelled, E expired, ...); null when not known. */
  cStatus: string | null;
  lastActivity: string;
  bytes: number;
  partFiles: number;
  /** False when it could not be checked against UploadDetail (upload file not known, or the database not readable). */
  bDocumentChecked: boolean;
}

export interface DryRunReport {
  mode: 'dry-run';
  bNothingRemoved: true;
  generatedAt: string;
  retentionDays: number;
  /** Uploads whose last activity is before this would be removed (generatedAt minus the retention). */
  lastActivityBefore: string;
  summary: {
    /** Distinct batches (UploadMaster) of the uploads, where known. */
    uploadSessions: number;
    /** Uploads whose batch is not known. */
    uploadsWithoutKnownSession: number;
    /** Distinct upload files; an upload whose upload file is not known counts as one. */
    uploadFiles: number;
    partFolders: number;
    partFiles: number;
    /** Sum of the sizes on disk of the files the cleaner would remove. */
    recoverableBytes: number;
    oldestLastActivity: string | null;
    newestLastActivity: string | null;
    notCheckedAgainstDocuments: number;
  };
  /** Part folders the cleaner would keep, by reason. */
  excluded: {
    recentActivity: number;
    partArriving: number;
    beingCompleted: number;
    /** Saved (UploadDetail C / V / CF / OF) or linked to a document (nBundledetailid). */
    savedDocument: number;
    unexpectedContent: number;
    notReadable: number;
  };
  /** Cut-off parts older than a day in folders that are kept (the cleaner would remove them one by one). */
  strayParts: { count: number; bytes: number };
  listCap: number;
  listed: number;
  truncated: boolean;
  /** Oldest last activity first. */
  uploads: DryRunUpload[];
}

interface UploadRef { nCaseid: string | null; nUPid: string | null; nUDid: string | null }
interface UploadFileRow { nUDid: string; nUPid: string | null; cName: string | null; cStatus: string | null; nBundledetailid: string | null; nCaseid: string | null }

/**
 * Owner decision D2 (2026-12-18): the cleaner's DRY RUN. With UPLOAD_CLEANER_MODE=dry-run, every hour (the cleaner's
 * schedule) it reports what the cleaner WOULD remove (UploadCleanerService.survey(): its own rules) and removes nothing:
 * unfinished uploads with no activity for the retention, no part arriving, not being completed, and not saved or linked
 * to a saved document. The report goes to DRY_RUN_REPORT_FILE and GET upload/cleaner/report (super admins); one summary
 * line per run goes to the `upload/cleaner` log.
 *
 * Read-only by construction: files are only listed and looked at; Redis is only read (getValue of
 * `upload-record/<identifier>`, keyExists of `upload-complete/<identifier>`); the database is only read with
 * DRY_RUN_UPLOAD_FILES_SQL. The only thing it writes is its own report file under logs/.
 */
@Injectable()
export class UploadCleanerDryRunService implements OnModuleInit, OnModuleDestroy {
  private timer: ReturnType<typeof setInterval> | null = null;
  private running = false;
  private latest: DryRunReport | null = null;

  constructor(
    private readonly config: ConfigService,
    private readonly cleaner: UploadCleanerService,
    private readonly redis: RedisDbService,
    private readonly db: DbService,
    private readonly logService: LogService,
  ) { }

  onModuleInit(): void {
    if (this.mode() !== 'dry-run') return;
    this.logService.info(`upload cleaner dry-run report every hour: nothing is removed; report in ${DRY_RUN_REPORT_FILE}`, LOG);
    this.timer = setInterval(() => {
      this.run().catch((error) => this.logService.error(`dry-run failed: ${error?.message ?? error}`, LOG));
    }, SWEEP_EVERY_MS);
    this.timer.unref?.();
  }

  onModuleDestroy(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /** The cleaner's mode in force (UPLOAD_CLEANER_MODE / UPLOAD_CLEANER_ENABLED). */
  mode(): CleanerMode {
    return cleanerMode(this.config);
  }

  /** One dry run at `now` (ms): the report, also kept and written; null when a run is already going. */
  async run(now: number = Date.now()): Promise<DryRunReport | null> {
    if (this.running) return null;
    this.running = true;
    try {
      const survey = await this.cleaner.survey(now);
      const refs = await this.recordsOf(survey.candidates);
      const rows = await this.uploadFilesOf([...refs.values()].map((r) => r.nUDid).filter((id): id is string => !!id));
      const report = this.build(now, survey, refs, rows);
      this.latest = report;
      await this.save(report);
      this.logService.info(summaryLine(report), LOG);
      return report;
    } finally {
      this.running = false;
    }
  }

  /** The latest report: the last run's, else the one in DRY_RUN_REPORT_FILE (kept across a restart); null when none. */
  async latestReport(): Promise<DryRunReport | null> {
    if (this.latest) return this.latest;
    try {
      const report = JSON.parse(await fsPromises.readFile(DRY_RUN_REPORT_FILE, 'utf8'));
      return report && typeof report === 'object' && report.mode === 'dry-run' ? report : null;
    } catch {
      return null;
    }
  }

  /** Case, batch and upload file of each candidate, as complete-upload / status remembered them (Redis, read only). */
  private async recordsOf(candidates: CleanerCandidate[]): Promise<Map<string, UploadRef>> {
    const refs = new Map<string, UploadRef>();
    for (const { identifier } of candidates) {
      let ref: UploadRef = { nCaseid: null, nUPid: null, nUDid: null };
      try {
        const raw = await this.redis.getValue(`${UPLOAD_RECORD_PREFIX}${identifier}`);
        if (typeof raw === 'string') {
          const value = JSON.parse(raw);
          ref = { nCaseid: uuidOrNull(value?.c), nUPid: uuidOrNull(value?.up), nUDid: uuidOrNull(value?.ud) };
        }
      } catch {
        // not readable: reported as not known
      }
      refs.set(identifier, ref);
    }
    return refs;
  }

  /** UploadDetail rows of these upload files (read-only), and the ids that could not be read. */
  private async uploadFilesOf(ids: string[]): Promise<{ rows: Map<string, UploadFileRow>; unread: Set<string> }> {
    const rows = new Map<string, UploadFileRow>();
    const unread = new Set<string>();
    const unique = [...new Set(ids.map((id) => id.toLowerCase()))];
    for (let i = 0; i < unique.length; i += UPLOAD_FILES_PER_READ) {
      const part = unique.slice(i, i + UPLOAD_FILES_PER_READ);
      let res: any;
      try {
        res = await this.db.rowQuery(DRY_RUN_UPLOAD_FILES_SQL, [part]);
      } catch (error) {
        res = { success: false, error: error?.message ?? error };
      }
      if (!res?.success || !Array.isArray(res.data)) {
        for (const id of part) unread.add(id);
        this.logService.warn(`dry-run: ${part.length} upload file(s) could not be checked against documents: ${res?.error ?? 'no answer'}`, LOG);
        continue;
      }
      for (const row of res.data) {
        if (typeof row?.nUDid === 'string') rows.set(row.nUDid.toLowerCase(), row);
      }
    }
    return { rows, unread };
  }

  private build(now: number, survey: UploadCleanerSurvey, refs: Map<string, UploadRef>,
    files: { rows: Map<string, UploadFileRow>; unread: Set<string> }): DryRunReport {
    const excluded = { ...survey.kept, savedDocument: 0 };
    const uploads: DryRunUpload[] = [];
    for (const candidate of survey.candidates) {
      const ref = refs.get(candidate.identifier) ?? { nCaseid: null, nUPid: null, nUDid: null };
      const nUDid = ref.nUDid?.toLowerCase() ?? null;
      const row = nUDid ? files.rows.get(nUDid) ?? null : null;
      if (row && (SAVED_STATUSES.has(String(row.cStatus ?? '').trim()) || row.nBundledetailid)) {
        excluded.savedDocument++;
        continue;
      }
      uploads.push({
        identifier: candidate.identifier,
        nCaseid: uuidOrNull(row?.nCaseid) ?? ref.nCaseid,
        nUPid: uuidOrNull(row?.nUPid) ?? ref.nUPid,
        nUDid,
        cFileName: (typeof row?.cName === 'string' && row.cName) || fileNameOf(candidate.identifier),
        cStatus: typeof row?.cStatus === 'string' ? row.cStatus.trim() : null,
        lastActivity: new Date(candidate.lastActivity).toISOString(),
        bytes: candidate.bytes,
        partFiles: candidate.partFiles,
        bDocumentChecked: !!nUDid && !files.unread.has(nUDid),
      });
    }
    uploads.sort((a, b) => a.lastActivity.localeCompare(b.lastActivity) || a.identifier.localeCompare(b.identifier));
    const sessions = new Set(uploads.map((u) => u.nUPid).filter((id): id is string => !!id));
    const uploadFileIds = new Set(uploads.map((u) => u.nUDid).filter((id): id is string => !!id));
    const listed = uploads.slice(0, DRY_RUN_LIST_CAP);
    return {
      mode: 'dry-run',
      bNothingRemoved: true,
      generatedAt: new Date(now).toISOString(),
      retentionDays: survey.retentionDays,
      lastActivityBefore: new Date(now - survey.retentionDays * DAY_MS).toISOString(),
      summary: {
        uploadSessions: sessions.size,
        uploadsWithoutKnownSession: uploads.filter((u) => !u.nUPid).length,
        uploadFiles: uploadFileIds.size + uploads.filter((u) => !u.nUDid).length,
        partFolders: uploads.length,
        partFiles: uploads.reduce((n, u) => n + u.partFiles, 0),
        recoverableBytes: uploads.reduce((n, u) => n + u.bytes, 0),
        oldestLastActivity: uploads[0]?.lastActivity ?? null,
        newestLastActivity: uploads[uploads.length - 1]?.lastActivity ?? null,
        notCheckedAgainstDocuments: uploads.filter((u) => !u.bDocumentChecked).length,
      },
      excluded,
      strayParts: { ...survey.strayParts },
      listCap: DRY_RUN_LIST_CAP,
      listed: listed.length,
      truncated: uploads.length > listed.length,
      uploads: listed,
    };
  }

  /** Writes the report over the previous one (its own file only); a failure is logged, never thrown. */
  private async save(report: DryRunReport): Promise<void> {
    try {
      await fsPromises.mkdir(path.dirname(DRY_RUN_REPORT_FILE), { recursive: true });
      await fsPromises.writeFile(DRY_RUN_REPORT_FILE, JSON.stringify(report, null, 2) + '\n', 'utf8');
    } catch (error) {
      this.logService.warn(`dry-run: the report could not be written to ${DRY_RUN_REPORT_FILE}: ${error?.code ?? error?.message ?? error}`, LOG);
    }
  }
}

function uuidOrNull(value: unknown): string | null {
  return typeof value === 'string' && UUID_RE.test(value) ? value.toLowerCase() : null;
}

/** The file name in a page identifier (`<file name>_<uuid>`); null for a bare venue identifier. */
function fileNameOf(identifier: string): string | null {
  return NAMED_IDENTIFIER_RE.exec(identifier)?.[1] ?? null;
}

function plural(n: number, word: string): string {
  return `${n} ${word}${n === 1 ? '' : 's'}`;
}

/** The one log line of a run. */
function summaryLine(r: DryRunReport): string {
  const s = r.summary;
  const x = r.excluded;
  return `dry-run (nothing was removed): would remove ${plural(s.partFolders, 'part folder')} (${plural(s.partFiles, 'file')}, ${s.recoverableBytes} bytes)`
    + ` of ${plural(s.uploadSessions, 'upload session')} (+${s.uploadsWithoutKnownSession} not known), ${plural(s.uploadFiles, 'upload file')};`
    + ` last activity ${s.oldestLastActivity ?? '-'} to ${s.newestLastActivity ?? '-'} (before ${r.lastActivityBefore});`
    + ` ${s.notCheckedAgainstDocuments} not checked against documents;`
    + ` kept: ${x.recentActivity} recent, ${x.partArriving} arriving, ${x.beingCompleted} being completed, ${x.savedDocument} saved document,`
    + ` ${x.unexpectedContent} unexpected content, ${x.notReadable} not readable;`
    + ` stray parts ${r.strayParts.count} (${r.strayParts.bytes} bytes)`;
}
