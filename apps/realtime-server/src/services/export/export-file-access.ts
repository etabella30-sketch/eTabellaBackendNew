import {
  ForbiddenException,
  InternalServerErrorException,
  Logger,
  NotFoundException,
  ServiceUnavailableException,
} from '@nestjs/common';
import type { Response } from 'express';
import * as fs from 'fs';
import * as path from 'path';
import { assertCaseAccessLimit, isCaseAccessEnforced } from '@app/global/case-access';
import type { CaseAccessGateService } from '@app/global/case-access';
import type { DbService } from '@app/global/db/pg/db.service';
import { assertExportAllowed } from '@app/global/utility/module-permission/module-permission';
import type { RealtimeUser } from '../../middleware/realtime-auth.middleware';
import { callerCanSeeSession } from '../session/session-access-gate';
import { isUuid, resolveInside } from '../utility/safe-path';

/**
 * Task 23: who may download a transcript export from <ASSETS>/realtime-transcripts/exports, and how it is sent.
 *
 * The folder was published without a token (express.static) until Task 23. The one file type a 3.0-era client still
 * needs from it is the transcript export PDF of POST transcript/annothighlightexport:
 * TranscriptpublishService.generateTranscriptDetail writes `t_<cTransid>_<nMasterid>.pdf` (nMasterid = the token user,
 * injected by RealtimeAuthInjectMiddleware) and returns that name as `path`. The file holds the exporter's own marks, so:
 *  - first, on every request, the token user's UserMaster row as it is now (EXPORT_CALLER_ACCOUNT_SQL, fix round 1):
 *    no row or not active (cStatus 'A') is refused, whatever the sign-in session (Redis) still says;
 *  - a platform admin by that row (UserMaster.isAdmin, read per request; not RealtimeAuth's isAdmin, which is the
 *    Redis flag set at sign-in) is served, as GET transcript/download already serves admins every file of the folder;
 *  - anyone else only their own file (the owner part of the name the server built), of a real transcript (not the
 *    placeholder the export uses when a session has no transcript: that name ties the file to no session), and only
 *    while they pass, for the transcript's session and its case as the server's own rows give them:
 *      1. realtime-server's session rule (callerCanSeeSession / SESSION_ACCESS_SQL: an RSessionDetail assignment or an
 *         ACTIVE TeamRelation row (cStatus 'A', Task 20 fix round 2 F1), each with NOT et_case_access_ended; session
 *         not soft-deleted; the caller is passed as a non-admin, so the Redis admin flag gives no shortcut there. An
 *         edge-token request would keep the any-status rule, but this route never sees one: the auth middleware's
 *         edge branch covers only the box's relay routes);
 *      2. the per-case access limit (assertCaseAccessLimit; inert unless CASE_ACCESS_ENFORCE is 'true');
 *      3. Export / Download (ED) of the Roles system (assertExportAllowed, et_pm_get_user_permission).
 * Nothing is cached here: every request reads the account and runs the three checks. The reused pieces keep only their
 * own caches: the session rule's is per request; the access-limit gate trusts a pass for 60 s and an "ended" answer for
 * 5 s (CaseAccessGateService); the ED read has none.
 * Other files of the folder (s_<nSesid>.pdf, output<nSesid>.html, *.html caches, <epoch>.docx, word-index temporaries)
 * are never served here: they name no owner, or are intermediates (task-23-report.md, Part A).
 */

const logger = new Logger('ExportFileAccess');

/** The transcript the export falls back to when a session has none (TranscriptpublishService.getAnnotHighlightExport). */
export const EXPORT_FALLBACK_TRANSCRIPT_ID = '39ce7608-e7ed-46e2-995c-bac91732e6fc';

const HEX_UUID = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}';
/** Exactly the name generateTranscriptDetail gives the PDF: t_<cTransid>_<owner>.pdf, nothing before or after. */
const EXPORT_FILE_RE = new RegExp(`^t_(${HEX_UUID})_(${HEX_UUID})\\.pdf$`);

/** $1 = cTransid. The transcript's session and that session's case, from the server's own rows; no row = no case. */
export const EXPORT_FILE_SCOPE_SQL = `SELECT t."nSesid"::text AS "nSesid", r."nCaseid"::text AS "nCaseid"
  FROM transcript."Transcripts" t JOIN "RSessionMaster" r ON r."nSesid" = t."nSesid"
 WHERE t."cTransid" = $1::uuid
 LIMIT 1`;

/**
 * $1 = nUserid. The token user's account as it is NOW (fix round 1, review I1): active = `cStatus = 'A'`, the rule
 * et_signin applies (sp-audit/sp/public/et_signin.sql:20) and realtime-server's edge path re-reads per request
 * (EDGE_USER_ACTIVE_SQL, middleware/realtime-edge-token.ts:133); admin = `isAdmin = true`, the per-request admin test of
 * the download / export / upload gates (CASE_ACCESS_ADMIN_SQL, libs/global/src/case-access/case-access-assert.ts:10-11).
 * No row: no account. A NULL in either column is not true.
 */
export const EXPORT_CALLER_ACCOUNT_SQL =
  `SELECT (u."cStatus" = 'A') AS "bActive", (u."isAdmin" = true) AS "bAdmin" FROM "UserMaster" u WHERE u."nUserid" = $1::uuid`;

/** The 400 body of GET transcript/download (Task 18), for the same mistake. */
export const INVALID_EXPORT_PATH = Object.freeze({ message: 'Invalid file path' });
const NOT_PERMITTED = 'You are not permitted to download this file';
const DOWNLOAD_FAILED = 'Could not download the file.';

export interface ExportFileName {
  /** The name as given (it matched the pattern, so it is one plain file name). */
  name: string;
  /** Lower-cased ids from the name. */
  cTransid: string;
  owner: string;
}

/** The parts of a transcript export PDF name, or null for any other value (400). */
export function parseExportFileName(value: unknown): ExportFileName | null {
  if (typeof value !== 'string') return null;
  const match = EXPORT_FILE_RE.exec(value);
  return match ? { name: value, cTransid: match[1].toLowerCase(), owner: match[2].toLowerCase() } : null;
}

/** <ASSETS>/realtime-transcripts/exports, the folder the writer uses; null when ASSETS is not configured. */
export function exportsDirOf(assets: unknown): string | null {
  return typeof assets === 'string' && assets ? path.resolve(assets, 'realtime-transcripts', 'exports') : null;
}

const refused = () => new ForbiddenException(NOT_PERMITTED);
const unavailable = () => new ServiceUnavailableException({ msg: -1, value: 'Try again' });
const failed = () => new InternalServerErrorException(DOWNLOAD_FAILED);
const notFound = () => new NotFoundException('File not found');

/** The transcript's session and case; null when there is none; 503 when the look-up fails. */
async function exportScope(db: Pick<DbService, 'rowQuery'>, cTransid: string): Promise<{ nSesid: string; nCaseid: string } | null> {
  let res: any;
  try {
    res = await db.rowQuery(EXPORT_FILE_SCOPE_SQL, [cTransid]);
  } catch (error) {
    logger.warn(`export scope look-up failed: ${(error as Error)?.message ?? 'error'}`);
    throw unavailable();
  }
  if (!res?.success || !Array.isArray(res.data)) {
    logger.warn('export scope look-up failed');
    throw unavailable();
  }
  const row = res.data[0];
  return row && isUuid(row.nSesid) && isUuid(row.nCaseid) ? { nSesid: row.nSesid, nCaseid: row.nCaseid } : null;
}

/**
 * The token user's account now (EXPORT_CALLER_ACCOUNT_SQL): null when there is no row; 503 when the look-up fails or
 * answers oddly. Only `true` counts as active / admin. The log names no error text (it could carry SQL).
 */
async function callerAccount(db: Pick<DbService, 'rowQuery'>, userId: string): Promise<{ bActive: boolean; bAdmin: boolean } | null> {
  let res: any;
  try {
    res = await db.rowQuery(EXPORT_CALLER_ACCOUNT_SQL, [userId]);
  } catch {
    logger.warn('export caller account look-up failed');
    throw unavailable();
  }
  if (!res?.success || !Array.isArray(res.data) || res.data.length > 1) {
    logger.warn('export caller account look-up failed');
    throw unavailable();
  }
  const row = res.data[0];
  return row ? { bActive: row.bActive === true, bAdmin: row.bAdmin === true } : null;
}

/**
 * Throws unless the token user may download export `file` (rules above): 403 refused (one body for every reason, so
 * nothing says whether the account, the transcript or the file exists), 403 / 503 from the access limit and the ED check
 * with their own bodies, 503 when the account or scope look-up fails. Never reads the file.
 */
export async function assertCallerCanDownloadExport(
  db: Pick<DbService, 'rowQuery' | 'executeRef'>,
  gate: Pick<CaseAccessGateService, 'check'>,
  user: RealtimeUser | undefined,
  file: ExportFileName,
  enforced: () => boolean = isCaseAccessEnforced,
): Promise<void> {
  if (!user || !isUuid(user.userId)) throw refused();
  // Fix round 1 (review I1): account status and the admin answer from UserMaster on every request, not the sign-in
  // session (RealtimeAuth's isAdmin is the Redis flag set at sign-in; a deactivated account keeps its session).
  const account = await callerAccount(db, user.userId);
  if (!account?.bActive) throw refused();
  if (account.bAdmin) return;
  // From here the caller is not an admin, whatever the sign-in session says: the session rule must not take the
  // Redis flag's admin shortcut either (callerCanSeeSession passes user.isAdmin on to canSeeSession).
  user = { ...user, isAdmin: false };
  if (file.owner !== user.userId.toLowerCase()) throw refused();
  if (file.cTransid === EXPORT_FALLBACK_TRANSCRIPT_ID) throw refused();
  const scope = await exportScope(db, file.cTransid);
  if (!scope) throw refused();
  if (!(await callerCanSeeSession(db, user, scope.nSesid))) throw refused();
  await assertCaseAccessLimit(gate, db, user.userId, [{ nCaseid: scope.nCaseid }], enforced, false);
  await assertExportAllowed(db, user.userId, { bAdmin: false, nCaseids: [scope.nCaseid] });
}

function isMissing(error: unknown): boolean {
  const code = (error as NodeJS.ErrnoException)?.code;
  return code === 'ENOENT' || code === 'ENOTDIR' || code === 'ELOOP';
}

/**
 * The real path of `name` when it is a regular file directly inside `exportsDir` (links resolved: one that leads out of
 * the folder counts as missing); null when there is no such file; 500 for any other failure.
 */
async function realExportPath(exportsDir: string, name: string): Promise<string | null> {
  const target = resolveInside(exportsDir, name);
  if (!target || path.dirname(target) !== path.resolve(exportsDir)) return null;
  let realDir: string;
  let realTarget: string;
  try {
    realDir = await fs.promises.realpath(exportsDir);
    realTarget = await fs.promises.realpath(target);
  } catch (error) {
    if (isMissing(error)) return null;
    logger.warn(`export file look-up failed: ${(error as NodeJS.ErrnoException)?.code ?? 'error'}`);
    throw failed();
  }
  return path.dirname(realTarget) === realDir ? realTarget : null;
}

/**
 * Streams export `name` from `exportsDir` as an attachment (PDF, nosniff, no-store). Call it only after
 * assertCallerCanDownloadExport: a missing file is a 404 here. Every failure before the first byte is a fixed-text
 * 404 / 500; a failure while streaming ends the connection.
 */
export async function sendExportFile(res: Response, exportsDir: string | null, name: string): Promise<void> {
  if (!exportsDir) {
    logger.warn('ASSETS is not configured: no export folder');
    throw failed();
  }
  const real = await realExportPath(exportsDir, name);
  if (!real) throw notFound();

  let handle: fs.promises.FileHandle;
  try {
    handle = await fs.promises.open(real, 'r');
  } catch (error) {
    if (isMissing(error)) throw notFound();
    logger.warn(`export file open failed: ${(error as NodeJS.ErrnoException)?.code ?? 'error'}`);
    throw failed();
  }
  let size: number;
  try {
    const stat = await handle.stat();
    if (!stat.isFile()) {
      await handle.close();
      throw notFound();
    }
    size = stat.size;
  } catch (error) {
    if (error instanceof NotFoundException) throw error;
    await handle.close().catch(() => undefined);
    logger.warn(`export file stat failed: ${(error as NodeJS.ErrnoException)?.code ?? 'error'}`);
    throw failed();
  }

  res.status(200);
  res.setHeader('Content-Type', 'application/pdf');
  res.setHeader('Content-Length', String(size));
  res.setHeader('Content-Disposition', `attachment; filename="${name}"`);
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Cache-Control', 'no-store');
  const stream = handle.createReadStream(); // closes the handle when it ends or is destroyed
  await new Promise<void>((resolve) => {
    stream.on('error', (error) => {
      logger.warn(`export file stream failed: ${(error as NodeJS.ErrnoException)?.code ?? 'error'}`);
      res.destroy();
      resolve();
    });
    res.on('close', () => {
      stream.destroy();
      resolve();
    });
    stream.pipe(res);
  });
}
