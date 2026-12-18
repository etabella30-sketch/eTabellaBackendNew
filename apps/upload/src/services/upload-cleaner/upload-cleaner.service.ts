import { Injectable, OnModuleDestroy, OnModuleInit } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Dirent, Stats, promises as fsPromises } from 'fs';
import * as path from 'path';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { LogService } from '@app/global/utility/log/log.service';
import { UPLOAD_CHUNK_ROOT, chunkDirFor, isSafeChunkIdentifier } from '../../utility/upload-paths';
import { DAY_MS, partFileKind, partsRetentionDays } from '../../utility/upload-parts';
import { UPLOAD_COMPLETE_PREFIX } from '../chunks-upload/chunks-upload.service';

const LOG = 'upload/cleaner';
/** The cleaner's schedule: a sweep (mode "on") or a dry-run report (mode "dry-run") every hour. */
export const SWEEP_EVERY_MS = 3600 * 1000;
/** A `<n>.<random>.part` (or a checksum being written) older than this is a leftover of a cut-off send. */
const STRAY_AFTER_MS = DAY_MS;

export interface UploadCleanerReport {
  /** Identifiers whose part folder was removed. */
  removedFolders: string[];
  /** `<identifier>/<file>` of stray parts removed from folders that were kept. */
  removedStrayParts: string[];
}

/** What a part folder holds, looked at without following any link. */
interface FolderLook {
  /** Newest whole part or kept checksum (ms); the folder's own time when it holds none. */
  lastActivity: number;
  /** Every file of an upload in it (part, checksum, arriving part, checksum being written): removed with the folder. */
  files: string[];
  /** Arriving parts / checksums being written that are older than a day. */
  stray: string[];
  /** A part younger than a day is in it: it may still be arriving. */
  arriving: boolean;
  /** Anything else (a folder, a link, a file of another name): the folder is then never removed. */
  unexpected: string[];
  /** Bytes of `files` (what removing the folder would free). */
  bytes: number;
  /** Bytes of `stray`. */
  strayBytes: number;
}

/** An unfinished upload whose part folder the cleaner would remove now (survey(): nothing is removed). */
export interface CleanerCandidate {
  identifier: string;
  /** Newest whole part or kept checksum (ms); the folder's own time when it holds none. */
  lastActivity: number;
  /** Files in the folder that would go with it (parts, checksums, cut-off parts). */
  partFiles: number;
  bytes: number;
}

/** What one sweep would do now, found without removing or writing anything (survey()). */
export interface UploadCleanerSurvey {
  retentionDays: number;
  candidates: CleanerCandidate[];
  /** Part folders the sweep would keep, by reason. */
  kept: {
    /** Last activity within the retention. */
    recentActivity: number;
    /** Expired, but a part younger than a day is arriving. */
    partArriving: number;
    /** Expired, but complete-upload claimed it (`upload-complete/<identifier>` in Redis): a join may be running. */
    beingCompleted: number;
    /** Expired, but it holds something that is not a file of an upload (kept whole). */
    unexpectedContent: number;
    /** The folder could not be read, or Redis could not say whether it is being completed. */
    notReadable: number;
  };
  /** Cut-off parts older than a day in folders that are kept (the sweep removes them one by one). */
  strayParts: { count: number; bytes: number };
}

/** UPLOAD_CLEANER_ENABLED: on only for "true" (any case); unset or anything else is off. */
export function cleanerEnabled(raw: unknown): boolean {
  return raw === true || (typeof raw === 'string' && raw.trim().toLowerCase() === 'true');
}

/** UPLOAD_CLEANER_MODE (owner decision D2, 2026-12-18). */
export type CleanerMode = 'off' | 'dry-run' | 'on';

/** UPLOAD_CLEANER_MODE as set: "off", "dry-run" or "on" (any case, spaces around ignored); unset or anything else is "off". */
export function parseCleanerMode(raw: unknown): CleanerMode {
  if (typeof raw !== 'string') return 'off';
  const value = raw.trim().toLowerCase();
  return value === 'dry-run' || value === 'on' ? value : 'off';
}

/**
 * What the cleaner does (D2, 2026-12-18):
 *  - "on" (removes the parts of expired uploads) ONLY when UPLOAD_CLEANER_MODE is "on" AND UPLOAD_CLEANER_ENABLED is
 *    "true", the switch removal always needed: neither alone removes anything;
 *  - "dry-run" when UPLOAD_CLEANER_MODE is "dry-run" (whatever UPLOAD_CLEANER_ENABLED says: a dry run never removes);
 *  - "off" otherwise (the default).
 */
export function cleanerMode(config: { get(key: string): unknown }): CleanerMode {
  const mode = parseCleanerMode(config.get('UPLOAD_CLEANER_MODE'));
  if (mode === 'on') return cleanerEnabled(config.get('UPLOAD_CLEANER_ENABLED')) ? 'on' : 'off';
  return mode;
}

/**
 * Upload redesign, owner decision D2 + safeguard G9: removes the temporary parts of unfinished uploads.
 *
 * Every hour, under the chunk root only (UPLOAD_CHUNK_ROOT), and only in real folders straight under it whose names
 * could be an upload identifier (a link is never followed, a file never taken for a folder):
 *  - a part folder whose last activity (newest part or kept checksum; the folder's own time when it holds none) is older
 *    than UPLOAD_PARTS_RETENTION_DAYS (7 by default) is removed, unless complete-upload has claimed it
 *    (`upload-complete/<identifier>` in Redis: a join may be running), a part is still arriving (younger than a day), or
 *    it holds anything that is not a file of an upload (then it is left whole and logged);
 *  - a stray `<n>.<random>.part` older than a day is removed from a folder that is kept.
 * It removes only files it recognises, one by one, then the empty folder (never a recursive delete); never a document,
 * never a database row (it has no database access). Every removal is logged to `upload/cleaner`.
 *
 * Removes only when UPLOAD_CLEANER_MODE is "on" AND UPLOAD_CLEANER_ENABLED is "true" (cleanerMode): removing files on
 * the production server waits for the owner's yes. In mode "dry-run" it never sweeps: UploadCleanerDryRunService
 * reports every hour what a sweep would remove (survey(), which removes and writes nothing).
 */
@Injectable()
export class UploadCleanerService implements OnModuleInit, OnModuleDestroy {
  private timer: ReturnType<typeof setInterval> | null = null;
  private busy = false;
  /** Told after a sweep which unfinished uploads it removed (upload records: mark them expired). */
  private readonly expiredListeners: ((identifiers: string[]) => Promise<unknown>)[] = [];

  constructor(
    private readonly config: ConfigService,
    private readonly redis: RedisDbService,
    private readonly logService: LogService,
  ) { }

  onModuleInit(): void {
    const mode = cleanerMode(this.config);
    if (mode === 'dry-run') {
      this.logService.info('upload cleaner is in dry-run: nothing is removed (UPLOAD_CLEANER_MODE is "dry-run")', LOG);
      return;
    }
    if (mode !== 'on') {
      this.logService.info('upload cleaner is off (it removes only with UPLOAD_CLEANER_MODE "on" and UPLOAD_CLEANER_ENABLED "true"): the parts of unfinished uploads are kept', LOG);
      const asked = parseCleanerMode(this.config.get('UPLOAD_CLEANER_MODE'));
      if (asked === 'on') {
        this.logService.warn('UPLOAD_CLEANER_MODE is "on" but UPLOAD_CLEANER_ENABLED is not "true": nothing is removed', LOG);
      } else if (cleanerEnabled(this.config.get('UPLOAD_CLEANER_ENABLED'))) {
        this.logService.warn('UPLOAD_CLEANER_ENABLED is "true" but UPLOAD_CLEANER_MODE is not "on": nothing is removed', LOG);
      }
      return;
    }
    this.logService.info(`upload cleaner is on: every hour, parts kept ${this.retentionDays()} days after their last activity`, LOG);
    this.timer = setInterval(() => {
      this.sweep().catch((error) => this.logService.error(`sweep failed: ${error?.message ?? error}`, LOG));
    }, SWEEP_EVERY_MS);
    this.timer.unref?.();
  }

  onModuleDestroy(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /**
   * Upload records (2026-12-17): `listener` is told, after each sweep that removed any, the identifiers of the unfinished
   * uploads whose parts were removed. The cleaner itself still reads and writes no database row (G9).
   */
  onExpired(listener: (identifiers: string[]) => Promise<unknown>): void {
    this.expiredListeners.push(listener);
  }

  /** One sweep of the chunk root at `now` (ms). A sweep asked for while one runs does nothing. */
  async sweep(now: number = Date.now()): Promise<UploadCleanerReport> {
    const report: UploadCleanerReport = { removedFolders: [], removedStrayParts: [] };
    if (this.busy) return report;
    this.busy = true;
    try {
      const folders = await this.partFolders();
      const retentionMs = this.retentionDays() * DAY_MS;
      for (const { id, dir } of folders) {
        try {
          await this.sweepFolder(id, dir, now, retentionMs, report);
        } catch (error) {
          this.logService.error(`could not check ${id}: ${error?.message ?? error}`, LOG);
        }
      }
      if (report.removedFolders.length || report.removedStrayParts.length) {
        this.logService.info(`sweep done: ${report.removedFolders.length} expired uploads removed, ${report.removedStrayParts.length} stray parts removed`, LOG);
      }
      if (report.removedFolders.length) {
        for (const listener of this.expiredListeners) {
          try {
            await listener([...report.removedFolders]);
          } catch (error) {
            this.logService.warn(`after the sweep, the expired uploads could not be recorded: ${error?.message ?? error}`, LOG);
          }
        }
      }
      return report;
    } finally {
      this.busy = false;
    }
  }

  /**
   * D2 dry run (2026-12-18): what one sweep at `now` would remove and keep, by the sweep's own rules, WITHOUT removing
   * or writing anything: the folders are only listed and looked at (lstat / readdir), Redis is only asked whether
   * complete-upload claimed an upload (keyExists), the expiry listeners are not told. Sizes are the files' sizes on disk.
   */
  async survey(now: number = Date.now()): Promise<UploadCleanerSurvey> {
    const retentionDays = this.retentionDays();
    const retentionMs = retentionDays * DAY_MS;
    const survey: UploadCleanerSurvey = {
      retentionDays,
      candidates: [],
      kept: { recentActivity: 0, partArriving: 0, beingCompleted: 0, unexpectedContent: 0, notReadable: 0 },
      strayParts: { count: 0, bytes: 0 },
    };
    for (const { id, dir } of await this.partFolders()) {
      let look: FolderLook | null;
      try {
        look = await this.look(dir, now);
      } catch (error) {
        survey.kept.notReadable++;
        this.logService.error(`dry-run: could not check ${id}: ${error?.message ?? error}`, LOG);
        continue;
      }
      if (!look) continue;
      const verdict = await this.wouldRemove(id, look, now, retentionMs);
      if (verdict === 'remove') {
        survey.candidates.push({ identifier: id, lastActivity: look.lastActivity, partFiles: look.files.length, bytes: look.bytes });
        continue;
      }
      survey.kept[verdict]++;
      // A kept folder loses its cut-off parts older than a day (sweepFolder).
      survey.strayParts.count += look.stray.length;
      survey.strayParts.bytes += look.strayBytes;
    }
    return survey;
  }

  /** The sweep's decision for one folder (sweepFolder + removeFolder), asked without removing anything. */
  private async wouldRemove(id: string, look: FolderLook, now: number, retentionMs: number)
    : Promise<'remove' | keyof UploadCleanerSurvey['kept']> {
    if (now - look.lastActivity <= retentionMs) return 'recentActivity';
    if (look.arriving) return 'partArriving';
    if (look.unexpected.length) return 'unexpectedContent';
    try {
      if (Number(await this.redis.keyExists(`${UPLOAD_COMPLETE_PREFIX}${id}`)) !== 0) return 'beingCompleted';
    } catch (error) {
      this.logService.error(`dry-run: kept ${id}: could not ask Redis whether it is being completed: ${error?.message ?? error}`, LOG);
      return 'notReadable';
    }
    return 'remove';
  }

  /** The part folders: real folders (not a link, not a file) straight under the chunk root, named like an upload identifier. */
  private async partFolders(): Promise<{ id: string; dir: string }[]> {
    const root = path.resolve(UPLOAD_CHUNK_ROOT);
    let entries: Dirent[];
    try {
      entries = await fsPromises.readdir(root, { withFileTypes: true });
    } catch (error) {
      if (error?.code === 'ENOENT') return []; // no upload yet
      throw error;
    }
    const folders: { id: string; dir: string }[] = [];
    for (const entry of entries) {
      if (!entry.isDirectory() || !isSafeChunkIdentifier(entry.name)) continue;
      const dir = chunkDirFor(entry.name);
      if (!dir || path.dirname(dir) !== root) continue;
      folders.push({ id: entry.name, dir });
    }
    return folders;
  }

  private retentionDays(): number {
    return partsRetentionDays(this.config.get('UPLOAD_PARTS_RETENTION_DAYS'));
  }

  private async sweepFolder(id: string, dir: string, now: number, retentionMs: number, report: UploadCleanerReport): Promise<void> {
    const look = await this.look(dir, now);
    if (!look) return;
    if (now - look.lastActivity > retentionMs && !look.arriving) {
      if (look.unexpected.length) {
        this.logService.warn(`kept ${id}: expired, but it holds ${look.unexpected.join(', ')}, which is not part of an upload`, LOG);
      } else if (await this.removeFolder(id, dir, now, retentionMs)) {
        report.removedFolders.push(id);
        return;
      }
    }
    for (const name of look.stray) {
      if (await removeFile(path.join(dir, name))) {
        report.removedStrayParts.push(`${id}/${name}`);
        this.logService.info(`removed stray part ${id}/${name} (older than a day)`, LOG);
      }
    }
  }

  /** Removes an expired part folder: its files one by one, then the empty folder. False when it is kept after all. */
  private async removeFolder(id: string, dir: string, now: number, retentionMs: number): Promise<boolean> {
    if (await this.claimed(id)) return false;
    // Looked at again just before removing: a part that arrived since, or a link put in its place, keeps it.
    const look = await this.look(dir, now);
    if (!look || look.arriving || look.unexpected.length || now - look.lastActivity <= retentionMs) return false;
    for (const name of look.files) await removeFile(path.join(dir, name));
    try {
      await fsPromises.rmdir(dir);
    } catch (error) {
      this.logService.warn(`kept ${id}: its files were removed but the folder was not (${error?.code ?? error?.message ?? error})`, LOG);
      return false;
    }
    this.logService.info(
      `removed the parts of unfinished upload ${id}: last activity ${new Date(look.lastActivity).toISOString()}, ${look.files.length} files`, LOG);
    return true;
  }

  /** True when complete-upload claimed the upload (a join may be running), or when Redis cannot say. */
  private async claimed(id: string): Promise<boolean> {
    try {
      return Number(await this.redis.keyExists(`${UPLOAD_COMPLETE_PREFIX}${id}`)) !== 0;
    } catch (error) {
      this.logService.error(`kept ${id}: could not ask Redis whether it is being completed: ${error?.message ?? error}`, LOG);
      return true;
    }
  }

  /** What `dir` holds, never following a link; null when it is gone or is no longer a real folder. */
  private async look(dir: string, now: number): Promise<FolderLook | null> {
    let folder: Stats;
    try {
      folder = await fsPromises.lstat(dir);
    } catch (error) {
      if (error?.code === 'ENOENT') return null;
      throw error;
    }
    if (!folder.isDirectory()) return null;
    const look: FolderLook = { lastActivity: folder.mtimeMs, files: [], stray: [], arriving: false, unexpected: [], bytes: 0, strayBytes: 0 };
    let newest: number | null = null;
    for (const entry of await fsPromises.readdir(dir, { withFileTypes: true })) {
      const kind = entry.isFile() ? partFileKind(entry.name) : null;
      if (!kind) {
        look.unexpected.push(entry.name);
        continue;
      }
      let stat: Stats;
      try {
        stat = await fsPromises.lstat(path.join(dir, entry.name));
      } catch (error) {
        if (error?.code === 'ENOENT') continue;
        throw error;
      }
      if (!stat.isFile()) {
        look.unexpected.push(entry.name);
        continue;
      }
      look.files.push(entry.name);
      look.bytes += stat.size;
      if (kind === 'part' || kind === 'checksum') {
        if (newest === null || stat.mtimeMs > newest) newest = stat.mtimeMs;
      } else if (now - stat.mtimeMs > STRAY_AFTER_MS) {
        look.stray.push(entry.name);
        look.strayBytes += stat.size;
      } else {
        look.arriving = true;
      }
    }
    if (newest !== null) look.lastActivity = newest;
    return look;
  }
}

/** Unlinks `file` when it is a regular file (never a link or a folder). True when removed. */
async function removeFile(file: string): Promise<boolean> {
  try {
    if (!(await fsPromises.lstat(file)).isFile()) return false;
    await fsPromises.unlink(file);
    return true;
  } catch (error) {
    if (error?.code === 'ENOENT') return false;
    throw error;
  }
}
