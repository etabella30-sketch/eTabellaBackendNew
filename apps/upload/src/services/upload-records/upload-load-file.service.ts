import {
  BadRequestException, ConflictException, ForbiddenException, Injectable, NotFoundException,
  ServiceUnavailableException,
} from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { assertUploadAllowed, dbModulePermissionReader } from '@app/global/utility/module-permission/module-permission';
import { UploadCaller, assertUploadCaseAccess, assertUploadWithinLimit, isUuid } from '../../auth/upload-access';
import { SavedDocument, UploadRecordsService, firstRefRow } from './upload-records.service';

/**
 * Load file: details written by the server (upload redesign 2026-12-17, PLAN 7.6; migration 17c). Behind
 * UPLOAD_RECORDS_ENABLED (404 / nothing at all while it is off).
 *
 * Owner 2026-12-17: only a Case Admin of the case or a Super Admin may have the details of a load file written by the
 * server (the rule of coreapi's "Edit columns", et_admin_update_bundle_details). The Excel / CSV itself is not stored
 * (its storage is not decided): only the rows the page matched, with their values, in the 17c tables.
 *
 *  register  POST upload/load-file          the page's matched rows of this batch (in parts of up to 5,000 rows); once
 *                                           every row is in: matched and confirmed (17c match / decide).
 *  applySaved                               after a document of the batch is saved (UploadRecordsService.onSaved): its
 *                                           row's non-empty values are written through et_admin_update_bundle_details
 *                                           and the result recorded (et_upload_loadfile_applied). Never throws.
 *  results   GET upload/load-file/results   the rows with their results.
 *
 * Reads are parameterised SQL; every write goes through a procedure. No path from a request is used on disk.
 */

export const LOAD_FILE_NOT_ADMIN =
  'Only a Case Admin of this case or a Super Admin can have the details of a load file written by the server.';
export const LOAD_FILE_NOT_STARTER = 'Only the person who started this upload can send its load file.';
export const LOAD_FILE_NOT_READER =
  'Only the person who started this upload, a Case Admin of this case or a Super Admin can see its load file.';
const TRY_AGAIN = 'The load file could not be saved. Try again.';

/** Most rows one request may carry (et_upload_loadfile_rows_add takes 5,000 at a time). */
export const LOAD_FILE_ROWS_PER_REQUEST = 5000;
/** Most rows a batch's load file may have. */
export const LOAD_FILE_ROWS_MAX = 200000;
/** Largest load file (the procedure's limit). */
export const LOAD_FILE_BYTES_MAX = 209715200;
/** The load file is not put in storage (not decided): its record says so instead of naming a stored version. */
export const LOAD_FILE_STORAGE_VERSION = 'not-stored';
/** Rows / results one procedure call takes. */
const PER_CALL = 5000;
/** Rows read back at a time. */
const READ_PAGE = 10000;

/** The details a row may carry, the column each goes to, and its most characters (et_admin_update_bundle_details). */
const DETAILS = {
  tab: { column: 'cTab', label: 'Tab', max: 50 },
  exhibitNo: { column: 'cExhibitno', label: 'Exhibit no.', max: 100 },
  description: { column: 'cDescription', label: 'Description', max: 1000 },
  date: { column: 'dIntrestDt', label: 'Date', max: 250 },
  author: { column: 'cAuthor', label: 'Author', max: 250 },
  bundle: { column: 'cBundletag', label: 'Bundle', max: 50 },
} as const;
type DetailKey = keyof typeof DETAILS;
const DETAIL_KEYS = Object.keys(DETAILS) as DetailKey[];
const ROW_KEYS = ['rowNo', 'relPath', 'nUDid', 'entryPath', 'match', 'values'];
const SOURCES = ['chosen', 'folder', 'zip'] as const;
const ACCEPTED = new Set(['auto', 'confirmed', 'chosen']);
// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;

export interface LoadFileRowReq {
  rowNo: number;
  /** The file's path as it was picked ('Vol 1/a.pdf'; a ZIP entry: the ZIP's path, then the path inside it). */
  relPath: string;
  /** The upload file (UploadDetail) of that path; for a ZIP entry, the ZIP's. */
  nUDid: string;
  /** For a ZIP entry: its path inside the ZIP. */
  entryPath?: string | null;
  /** 'exact' (default) or 'confirmed' (a suggestion or choice the person accepted on the page). */
  match?: 'exact' | 'confirmed';
  values: Partial<Record<DetailKey, string | null>>;
}

export interface LoadFileRegisterReq {
  nCaseid: string;
  nUPid: string;
  nSectionid: string;
  fileName: string;
  fileBytes: number;
  fileSha256: string;
  sheetName?: string | null;
  source?: 'chosen' | 'folder' | 'zip';
  innerPath?: string | null;
  nRowsTotal: number;
  rows: LoadFileRowReq[];
}

export interface LoadFileResultsReq {
  nCaseid: string;
  nUPid: string;
  nPage?: number | string;
  nPageSize?: number | string;
}

interface CleanRow {
  nRowno: number;
  relPath: string;
  nUDid: string;
  entryPath: string | null;
  match: 'exact' | 'confirmed';
  values: Partial<Record<DetailKey, string>>;
}

interface CleanReq {
  nCaseid: string;
  nUPid: string;
  nSectionid: string;
  cName: string;
  cType: 'xlsx' | 'csv';
  nBytes: number;
  cSha256: string;
  sheetName: string | null;
  cSource: typeof SOURCES[number];
  cInnerPath: string | null;
  nRowsTotal: number;
  rows: CleanRow[];
}

/** The newest load file of a batch, as the upload app reads it. */
interface LoadFileHeader {
  nLoadfileid: string;
  nCaseid: string;
  nSectionid: string | null;
  nOwnerid: string;
  cStatus: string;
  cName: string;
  cSha256: string;
  nBytes: number;
  nRows: number;
}

interface ApplyResult {
  cResult: 'applied' | 'unchanged' | 'refused' | 'skipped' | 'failed';
  cMessage: string | null;
  nBlogid: string | null;
  jChanges?: { field: string; old: string | null; new: string | null }[];
}

/** The batch: its case, section and the person who started it. */
export const LOAD_FILE_BATCH_SQL = `SELECT um."nCaseid"::text AS "nCaseid", um."nSectionid"::text AS "nSectionid",
  um."nUserid"::text AS "nUserid" FROM "UploadMaster" um WHERE um."nUPid" = $1::uuid`;

/** Which of the upload files named ($2) are files of this batch ($1), and which are ZIPs. */
export const LOAD_FILE_FILES_SQL = `SELECT ud."nUDid"::text AS "nUDid", upper(COALESCE(ud."cType", '')) = 'ZIP' AS "bZip"
  FROM "UploadDetail" ud WHERE ud."nUPid" = $1::uuid AND ud."nUDid" = ANY($2::uuid[])`;

/** The newest load file of a batch. */
export const LOAD_FILE_HEADER_SQL = `SELECT l."nLoadfileid"::text AS "nLoadfileid", l."nCaseid"::text AS "nCaseid",
  l."nSectionid"::text AS "nSectionid", l."nOwnerid"::text AS "nOwnerid", l."cStatus", l."cName", l."cSha256",
  l."nBytes", l."nRows"
  FROM "UploadLoadFile" l WHERE l."nUPid" = $1::uuid ORDER BY l."nVersion" DESC LIMIT 1`;

/** Rows of a load file after row $2, $3 at a time (read back to match them once every row is in). */
export const LOAD_FILE_ROWS_PAGE_SQL = `SELECT r."nRowno", r."jValues" FROM "UploadLoadFileRow" r
 WHERE r."nLoadfileid" = $1::uuid AND r."nRowno" > $2::int ORDER BY r."nRowno" LIMIT $3::int`;

/** The row of a saved document: matched to its upload file ($2) and, for a ZIP entry, the path inside the ZIP ($3). */
export const LOAD_FILE_ROW_OF_SQL = `SELECT r."nRowno", r."jValues", r."cMatch", r."cDecision" FROM "UploadLoadFileRow" r
 WHERE r."nLoadfileid" = $1::uuid AND r."nUDid" = $2::uuid AND r."cEntryPath" IS NOT DISTINCT FROM $3::text
 ORDER BY r."nRowno" LIMIT 2`;

/** The saved document: its folder, section and status. */
export const LOAD_FILE_DOCUMENT_SQL = `SELECT bd."nBundleid"::text AS "nBundleid", bd."nSectionid"::text AS "nSectionid", bd."cStatus"
  FROM "BundleDetail" bd WHERE bd."nBundledetailid" = $1::uuid`;

/** What a Batch file write changed on one document (old -> new). */
export const LOAD_FILE_CHANGES_SQL = `SELECT d.column_name, d.old_value, d.new_value FROM "BatchlogDetail" d
 WHERE d."nBlogid" = $1::uuid AND d."nBundledetailid" = $2::uuid`;

/** Upload files of a page of rows that were cancelled or have expired (their file will never be saved). */
export const LOAD_FILE_ENDED_SQL = `SELECT ud."nUDid"::text AS "nUDid", ud."cStatus" FROM "UploadDetail" ud
 WHERE ud."nUDid" = ANY($1::uuid[]) AND ud."cStatus" IN ('X', 'E')`;

/** A path inside a ZIP the way the unpacking reads it: `/` between folders, no leading `/` or `./`, NFC. */
export function normalizeEntryPath(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const parts = value.normalize('NFC').replace(/\\/g, '/').split('/').filter((p) => p !== '' && p !== '.');
  return parts.length ? parts.join('/') : null;
}

function refusalOf(res: any): string | null {
  const row = firstRefRow(res);
  return row && row.msg !== 1 ? String(row.value ?? 'Refused.') : null;
}

function chunks<T>(list: readonly T[], size: number): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < list.length; i += size) out.push(list.slice(i, i + size));
  return out;
}

function lower(id: string): string {
  return id.toLowerCase();
}

/** The request, checked and cleaned (400 naming the row otherwise). Nothing is asked of the database. */
export function cleanLoadFileRequest(body: LoadFileRegisterReq): CleanReq {
  const bad = (message: string) => new BadRequestException(message);
  if (!isUuid(body?.nCaseid) || !isUuid(body?.nUPid) || !isUuid(body?.nSectionid)) {
    throw bad('A case, a section and an upload batch are required.');
  }
  const cName = typeof body.fileName === 'string' ? body.fileName.trim() : '';
  const ext = /\.(xlsx|csv)$/i.exec(cName)?.[1]?.toLowerCase() as 'xlsx' | 'csv' | undefined;
  if (!cName || cName.length > 260 || /[/\\]/.test(cName) || CONTROL.test(cName) || !ext) {
    throw bad('The load file name must be the name of an .xlsx or .csv file (at most 260 characters).');
  }
  if (!Number.isSafeInteger(body.fileBytes) || body.fileBytes < 0 || body.fileBytes > LOAD_FILE_BYTES_MAX) {
    throw bad('The load file size is missing or too large.');
  }
  if (typeof body.fileSha256 !== 'string' || !/^[0-9a-f]{64}$/i.test(body.fileSha256)) {
    throw bad('The SHA-256 of the load file must be 64 hexadecimal characters.');
  }
  const sheet = body.sheetName ?? null;
  if (sheet !== null && (typeof sheet !== 'string' || sheet.length > 260)) throw bad('The sheet name is at most 260 characters.');
  const cSource = body.source ?? 'chosen';
  if (!SOURCES.includes(cSource as any)) throw bad('Unknown load file source.');
  const inner = body.innerPath ?? null;
  if (inner !== null && (typeof inner !== 'string' || inner.length > 2000 || CONTROL.test(inner))) {
    throw bad('The place of the load file is at most 2000 characters.');
  }
  if (cSource !== 'chosen' && !inner?.trim()) throw bad('The place of the load file inside the folder or ZIP is missing.');
  if (!Array.isArray(body.rows) || body.rows.length < 1 || body.rows.length > LOAD_FILE_ROWS_PER_REQUEST) {
    throw bad(`Send between 1 and ${LOAD_FILE_ROWS_PER_REQUEST} rows at a time.`);
  }
  if (!Number.isSafeInteger(body.nRowsTotal) || body.nRowsTotal < body.rows.length || body.nRowsTotal > LOAD_FILE_ROWS_MAX) {
    throw bad(`The number of rows in all (nRowsTotal) must be at least the rows sent and at most ${LOAD_FILE_ROWS_MAX}.`);
  }
  const seen = new Set<number>();
  const rows = body.rows.map((row) => cleanRow(row, seen));
  return {
    nCaseid: lower(body.nCaseid), nUPid: lower(body.nUPid), nSectionid: lower(body.nSectionid), cName, cType: ext,
    nBytes: body.fileBytes, cSha256: body.fileSha256.toLowerCase(), sheetName: sheet?.trim() || null, cSource: cSource as any,
    cInnerPath: inner?.trim() || null, nRowsTotal: body.nRowsTotal, rows,
  };
}

function cleanRow(row: LoadFileRowReq, seen: Set<number>): CleanRow {
  const rowNo = (row as any)?.rowNo;
  if (!Number.isSafeInteger(rowNo) || rowNo < 1 || rowNo > 1000001) {
    throw new BadRequestException('A row number is missing or not valid (1 to 1,000,001).');
  }
  const bad = (message: string) => new BadRequestException(`Row ${rowNo}: ${message}`);
  if (typeof row !== 'object' || Array.isArray(row)) throw bad('the row is not valid.');
  const unknown = Object.keys(row).find((k) => !ROW_KEYS.includes(k));
  if (unknown) throw bad(`"${unknown}" is not a field of a row.`);
  if (seen.has(rowNo)) throw new BadRequestException(`Row ${rowNo} is listed twice.`);
  seen.add(rowNo);
  const relPath = typeof row.relPath === 'string' ? row.relPath.trim() : '';
  if (!relPath || relPath.length > 2000 || CONTROL.test(relPath)) throw bad('the path is missing, too long or not valid.');
  if (!isUuid(row.nUDid)) throw bad('the upload file is not an upload file id.');
  let entryPath: string | null = null;
  if (row.entryPath !== undefined && row.entryPath !== null) {
    const raw = typeof row.entryPath === 'string' ? row.entryPath : '';
    entryPath = normalizeEntryPath(raw);
    if (!entryPath || entryPath.length > 2000 || CONTROL.test(entryPath) || entryPath.split('/').includes('..')) {
      throw bad('the path inside the ZIP is missing, too long or not safe.');
    }
  }
  const match = row.match ?? 'exact';
  if (match !== 'exact' && match !== 'confirmed') throw bad('the match must be "exact" or "confirmed".');
  const given = row.values;
  if (!given || typeof given !== 'object' || Array.isArray(given)) throw bad('the values must be an object.');
  const values: Partial<Record<DetailKey, string>> = {};
  for (const [key, value] of Object.entries(given)) {
    if (!DETAIL_KEYS.includes(key as DetailKey)) throw bad(`"${key}" is not a detail a load file can write.`);
    if (value === null || value === undefined) continue;
    const rule = DETAILS[key as DetailKey];
    if (typeof value !== 'string') throw bad(`${rule.label} must be text.`);
    const text = value.trim();
    if (!text) continue; // an empty cell never erases a value
    if (text.length > rule.max) throw bad(`${rule.label} can have at most ${rule.max} characters.`);
    values[key as DetailKey] = text;
  }
  const clean: CleanRow = { nRowno: rowNo, relPath, nUDid: lower(row.nUDid), entryPath, match, values };
  if (JSON.stringify(jValuesOf(clean)).length > 32000) throw bad('the values are too long.');
  return clean;
}

/** What is kept of a row (UploadLoadFileRow."jValues"): the path, the file it names and its non-empty values. */
function jValuesOf(row: CleanRow): Record<string, unknown> {
  return { relPath: row.relPath, nUDid: row.nUDid, entryPath: row.entryPath, match: row.match, values: row.values };
}

/** The values of a stored row, only known details with text. */
function storedValues(jValues: any): Partial<Record<DetailKey, string>> {
  const out: Partial<Record<DetailKey, string>> = {};
  const values = jValues?.values;
  if (!values || typeof values !== 'object') return out;
  for (const key of DETAIL_KEYS) {
    const v = values[key];
    if (typeof v === 'string' && v.trim()) out[key] = v.trim();
  }
  return out;
}

@Injectable()
export class UploadLoadFileService {
  /** Wait (ms) before recording a result again when the stored file of a ZIP entry was not written yet. */
  retryDelayMs = 2000;
  /** How long (ms) a batch's load file (or that it has none) is kept in memory for the documents being saved. */
  headerTtlMs = 30000;
  private readonly headers = new Map<string, { at: number; header: LoadFileHeader | null }>();
  private readonly locks = new Map<string, Promise<unknown>>();

  constructor(
    private readonly db: DbService,
    private readonly gate: CaseAccessGateService,
    private readonly records: UploadRecordsService,
  ) { }

  // ---- POST upload/load-file

  async register(body: LoadFileRegisterReq, caller: UploadCaller, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
    if (!this.records?.enabled) throw new NotFoundException();
    const req = cleanLoadFileRequest(body);
    const userId = caller?.userId;
    // The rule of the other upload routes: the case (with the section and the batch), the access limit, the upload
    // permission. Then the owner's rule: Case Admin of the case or Super Admin. Then 17c's: the batch's starter.
    await assertUploadCaseAccess(this.db, userId, { nCaseid: req.nCaseid, nSectionid: req.nSectionid, nUPids: [req.nUPid] });
    await assertUploadWithinLimit(this.gate, this.db, userId, { nCaseid: req.nCaseid });
    await assertUploadAllowed(dbModulePermissionReader(this.db), userId, req.nCaseid);
    if (!isSuperAdmin && !(await this.caseAdmin(req.nCaseid, userId))) throw new ForbiddenException(LOAD_FILE_NOT_ADMIN);
    const batch = await this.batch(req.nUPid);
    if (!batch || batch.nCaseid !== req.nCaseid) throw new ForbiddenException('You are not permitted to use this case');
    if (batch.nSectionid !== req.nSectionid) throw new BadRequestException('This upload is not in this section.');
    if (batch.nUserid !== lower(userId)) throw new ForbiddenException(LOAD_FILE_NOT_STARTER);
    await this.assertFilesOfBatch(req);
    return this.locked(req.nUPid, () => this.store(req, lower(userId)));
  }

  private async store(req: CleanReq, userId: string): Promise<Record<string, unknown>> {
    let lf = await this.readHeader(req.nUPid, true);
    const same = !!lf && lf.cName === req.cName && lf.cSha256 === req.cSha256 && Number(lf.nBytes) === req.nBytes
      && Number(lf.nRows) === req.nRowsTotal;
    if (lf && ['cancelled', 'expired'].includes(lf.cStatus)) throw new ConflictException('This upload was cancelled or has expired.');
    if (lf && ['confirmed', 'applying', 'done'].includes(lf.cStatus)) {
      if (!same) {
        throw new ConflictException('Details from a load file are already used for this upload; another load file cannot be added.');
      }
      return { msg: 1, nLoadfileid: lf.nLoadfileid, cStatus: lf.cStatus, nReceived: Number(lf.nRows), nRowsTotal: Number(lf.nRows), bComplete: true, bAlready: true };
    }
    if (!lf || !same || lf.cStatus === 'superseded') lf = await this.add(req, userId);

    let nReceived = Number(lf.nRows);
    let bComplete = true;
    if (lf.cStatus === 'received') {
      const answer = await this.call('upload_loadfile_rows_add', {
        nMasterid: userId, nLoadfileid: lf.nLoadfileid,
        jRows: req.rows.map((r) => ({ nRowno: r.nRowno, bFolder: false, cPathKey: r.relPath, jValues: jValuesOf(r) })),
      });
      nReceived = Number(answer.nReceived) || 0;
      bComplete = answer.bComplete === true;
    }
    const out: Record<string, unknown> = { msg: 1, nLoadfileid: lf.nLoadfileid, cStatus: lf.cStatus, nReceived, nRowsTotal: req.nRowsTotal, bComplete, bAlready: false };
    if (!bComplete) return out;
    const counts = await this.matchAndConfirm(lf, userId);
    this.headers.delete(req.nUPid);
    return { ...out, cStatus: 'confirmed', nReceived: req.nRowsTotal, ...counts };
  }

  /** A new load file (version) for the batch. Not stored in the bucket: its record names a reserved key, 'not-stored'. */
  private async add(req: CleanReq, userId: string): Promise<LoadFileHeader> {
    const answer = await this.call('upload_loadfile_add', {
      nMasterid: userId, nCaseid: req.nCaseid, nUPid: req.nUPid, cName: req.cName, cType: req.cType, cSource: req.cSource,
      cInnerPath: req.cInnerPath, cPath: `doc/case${req.nCaseid}/loadfiles/${req.nUPid}/load-file.${req.cType}`,
      cVersion: LOAD_FILE_STORAGE_VERSION, nBytes: req.nBytes, cSha256: req.cSha256, nRows: req.nRowsTotal,
      jColumns: req.sheetName ? { sheet: req.sheetName } : {}, cPathPrefix: null,
    });
    if (!isUuid(answer.nLoadfileid)) throw new ServiceUnavailableException(TRY_AGAIN);
    return {
      nLoadfileid: lower(answer.nLoadfileid), nCaseid: req.nCaseid, nSectionid: req.nSectionid, nOwnerid: userId,
      cStatus: 'received', cName: req.cName, cSha256: req.cSha256, nBytes: req.nBytes, nRows: req.nRowsTotal,
    };
  }

  /**
   * Every row is in: each is matched to the file the page named (exact, or a suggestion the person confirmed); two rows
   * naming the same document are a conflict (neither is written, PLAN 7.3). Then the import is confirmed.
   */
  private async matchAndConfirm(lf: LoadFileHeader, userId: string): Promise<Record<string, number>> {
    const rows = await this.readAllRows(lf.nLoadfileid);
    const byTarget = new Map<string, number>();
    for (const r of rows) {
      const key = `${r.nUDid}\u0000${r.entryPath ?? ''}`;
      byTarget.set(key, (byTarget.get(key) ?? 0) + 1);
    }
    const counts = { nExact: 0, nConfirmed: 0, nConflict: 0 };
    const items = rows.map((r) => {
      if (!r.nUDid || (byTarget.get(`${r.nUDid}\u0000${r.entryPath ?? ''}`) ?? 0) > 1) {
        counts.nConflict++;
        return { nRowno: r.nRowno, cMatch: 'conflict' };
      }
      if (r.match === 'confirmed') counts.nConfirmed++;
      else counts.nExact++;
      return { nRowno: r.nRowno, cMatch: r.match === 'confirmed' ? 'suggested' : 'exact', nUDid: r.nUDid, cEntryPath: r.entryPath };
    });
    const parts = chunks(items, PER_CALL);
    for (let i = 0; i < parts.length; i++) {
      await this.call('upload_loadfile_match', { nMasterid: userId, nLoadfileid: lf.nLoadfileid, bLast: i === parts.length - 1, jRows: parts[i] });
    }
    const confirm = items.filter((r) => r.cMatch === 'suggested').map((r) => ({ nRowno: r.nRowno, cDecision: 'confirmed' }));
    const decided = confirm.length ? chunks(confirm, PER_CALL) : [[]];
    for (let i = 0; i < decided.length; i++) {
      await this.call('upload_loadfile_decide', {
        nMasterid: userId, nLoadfileid: lf.nLoadfileid, cSource: 'upload-page', bConfirm: i === decided.length - 1, jRows: decided[i],
      });
    }
    return counts;
  }

  private async readAllRows(nLoadfileid: string): Promise<{ nRowno: number; nUDid: string | null; entryPath: string | null; match: string }[]> {
    const out: { nRowno: number; nUDid: string | null; entryPath: string | null; match: string }[] = [];
    let after = 0;
    for (;;) {
      const res = await this.query(LOAD_FILE_ROWS_PAGE_SQL, [nLoadfileid, after, READ_PAGE]);
      for (const row of res) {
        const v = typeof row.jValues === 'string' ? JSON.parse(row.jValues) : row.jValues;
        out.push({
          nRowno: Number(row.nRowno), nUDid: isUuid(v?.nUDid) ? lower(v.nUDid) : null,
          entryPath: normalizeEntryPath(v?.entryPath), match: v?.match === 'confirmed' ? 'confirmed' : 'exact',
        });
      }
      if (res.length < READ_PAGE) return out;
      after = Number(res[res.length - 1].nRowno);
    }
  }

  private async assertFilesOfBatch(req: CleanReq): Promise<void> {
    const ids = [...new Set(req.rows.map((r) => r.nUDid))];
    const found = new Map<string, boolean>();
    for (const row of await this.query(LOAD_FILE_FILES_SQL, [req.nUPid, ids])) found.set(lower(String(row.nUDid)), row.bZip === true);
    for (const r of req.rows) {
      if (!found.has(r.nUDid)) throw new BadRequestException(`Row ${r.nRowno}: the file is not in this upload.`);
      if (r.entryPath && !found.get(r.nUDid)) throw new BadRequestException(`Row ${r.nRowno}: only a ZIP has a path inside it.`);
    }
  }

  // ---- After a document of the batch is saved

  /**
   * The document's row (if the batch has a confirmed load file and a row for this upload file, + path inside its ZIP)
   * is written through et_admin_update_bundle_details as the uploader, non-empty values only, and the result recorded.
   * Never throws; a failure is a warning (upload/records) and, when it can be, a 'failed' result.
   */
  async applySaved(saved: SavedDocument): Promise<void> {
    if (!this.records?.enabled) return;
    try {
      if (!isUuid(saved?.nUPid) || !isUuid(saved?.nCaseid) || !isUuid(saved?.nUDid) || !isUuid(saved?.nBundledetailid)) return;
      const lf = await this.cachedHeader(lower(saved.nUPid));
      if (!lf || lf.nCaseid !== lower(saved.nCaseid) || !['confirmed', 'applying'].includes(lf.cStatus)) return;
      const found = await this.query(LOAD_FILE_ROW_OF_SQL, [lf.nLoadfileid, lower(saved.nUDid), normalizeEntryPath(saved.cEntryPath)]);
      if (found.length !== 1 || !ACCEPTED.has(found[0].cDecision) || found[0].cMatch === 'conflict') return;
      const row = found[0];
      const jValues = typeof row.jValues === 'string' ? JSON.parse(row.jValues) : row.jValues;
      const nBundledetailid = lower(saved.nBundledetailid);
      const result = await this.write(lf, nBundledetailid, storedValues(jValues));
      await this.recordResult(lf, Number(row.nRowno), nBundledetailid, result);
    } catch (error) {
      this.records.warn(`load file details of document ${saved?.nBundledetailid}: ${error?.message ?? error}`);
    }
  }

  private async write(lf: LoadFileHeader, nBundledetailid: string, values: Partial<Record<DetailKey, string>>): Promise<ApplyResult> {
    const file: Record<string, string> = { nBundledetailid };
    for (const key of DETAIL_KEYS) if (key !== 'bundle' && values[key]) file[DETAILS[key].column] = values[key]!;
    const docs = await this.query(LOAD_FILE_DOCUMENT_SQL, [nBundledetailid]);
    if (!docs.length) return { cResult: 'failed', cMessage: 'The document was not found.', nBlogid: null };
    const folder = docs[0].nBundleid ? lower(String(docs[0].nBundleid)) : null;
    const notes: string[] = [];
    const jFolders: { nBundleid: string; cBundletag: string }[] = [];
    if (values.bundle) {
      if (folder) jFolders.push({ nBundleid: folder, cBundletag: values.bundle });
      else notes.push('The folder reference was not written: the document is not in a folder.');
    }
    if (Object.keys(file).length === 1 && !jFolders.length) {
      return { cResult: 'skipped', cMessage: notes[0] ?? 'The row has no details to write.', nBlogid: null };
    }
    let res: any;
    try {
      res = await this.db.executeRef('admin_update_bundle_details', {
        nCaseid: lf.nCaseid, nSectionid: lf.nSectionid, nMasterid: lf.nOwnerid,
        cSource: `Load file: ${lf.cName}`.slice(0, 200), jFiles: [file], jFolders,
      });
    } catch (error) {
      return { cResult: 'failed', cMessage: `The details could not be written: ${String(error?.message ?? error)}`.slice(0, 1000), nBlogid: null };
    }
    const answer = firstRefRow(res);
    if (!answer) return { cResult: 'failed', cMessage: 'The details could not be written: no answer from the database.', nBlogid: null };
    if (answer.msg !== 1) return { cResult: 'refused', cMessage: String(answer.value ?? 'Refused.').slice(0, 1000), nBlogid: null };
    const message = notes.length ? notes.join(' ') : null;
    if (!(Number(answer.nChanged) > 0) || !isUuid(answer.nBlogid)) return { cResult: 'unchanged', cMessage: message, nBlogid: null };
    const nBlogid = lower(answer.nBlogid);
    let jChanges: ApplyResult['jChanges'];
    try {
      jChanges = (await this.query(LOAD_FILE_CHANGES_SQL, [nBlogid, nBundledetailid]))
        .map((c) => ({ field: String(c.column_name), old: c.old_value ?? null, new: c.new_value ?? null }));
      if (JSON.stringify(jChanges).length > 32000) jChanges = undefined;
    } catch {
      jChanges = undefined; // the Batch file log keeps them anyway
    }
    return { cResult: 'applied', cMessage: message, nBlogid, ...(jChanges ? { jChanges } : {}) };
  }

  /** et_upload_loadfile_applied; once more after a short wait when the ZIP entry's stored file was not recorded yet. */
  private async recordResult(lf: LoadFileHeader, nRowno: number, nBundledetailid: string, result: ApplyResult): Promise<void> {
    const params = {
      nMasterid: lf.nOwnerid, nLoadfileid: lf.nLoadfileid, bLast: false,
      jResults: [{ nRowno, nBundledetailid, cResult: result.cResult, cMessage: result.cMessage, nBlogid: result.nBlogid,
        ...(result.jChanges ? { jChanges: result.jChanges } : {}) }],
    };
    for (let attempt = 0; attempt < 2; attempt++) {
      const res = await this.db.executeRef('upload_loadfile_applied', params);
      const row = firstRefRow(res);
      if (row?.msg === 1) return;
      const reason = row ? String(row.value ?? 'refused') : String(res?.error?.message ?? res?.error ?? 'no answer');
      if (attempt === 0 && /did not come from the file/i.test(reason)) {
        await new Promise((done) => setTimeout(done, this.retryDelayMs));
        continue;
      }
      this.records.warn(`load file row ${nRowno} (document ${nBundledetailid}, ${result.cResult}) not recorded: ${reason}`);
      return;
    }
  }

  // ---- GET upload/load-file/results

  async results(query: LoadFileResultsReq, caller: UploadCaller, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
    if (!this.records?.enabled) throw new NotFoundException();
    if (!isUuid(query?.nCaseid) || !isUuid(query?.nUPid)) throw new BadRequestException('A case and an upload batch are required.');
    const nCaseid = lower(query.nCaseid);
    const nUPid = lower(query.nUPid);
    const nPage = Math.max(1, Math.floor(Number(query.nPage ?? 1)) || 1);
    const nPageSize = Math.min(1000, Math.max(1, Math.floor(Number(query.nPageSize ?? 200)) || 200));
    const userId = caller?.userId;
    await assertUploadCaseAccess(this.db, userId, { nCaseid, nUPids: [nUPid] });
    await assertUploadWithinLimit(this.gate, this.db, userId, { nCaseid });
    const batch = await this.batch(nUPid);
    if (!batch || batch.nCaseid !== nCaseid) throw new ForbiddenException('You are not permitted to use this case');
    if (!isSuperAdmin && batch.nUserid !== lower(userId) && !(await this.caseAdmin(nCaseid, userId))) {
      throw new ForbiddenException(LOAD_FILE_NOT_READER);
    }
    const head = firstRefRow(await this.callRaw('upload_loadfile_get', { cView: 'case', nCaseid, nUPid }));
    if (!head || head.msg !== 1 || !isUuid(head.nLoadfileid)) return { msg: 1, loadFile: null, nPage, nPageSize, nTotal: 0, rows: [] };
    const res = await this.callRaw('upload_loadfile_rows', { cView: 'case', nCaseid, nLoadfileid: head.nLoadfileid, nPage, nPageSize });
    const list: any[] = res?.success ? (res.data?.[0] ?? []).filter((r: any) => r?.msg === 1) : [];
    const ids = [...new Set(list.map((r) => r.nUDid ?? r.jValues?.nUDid).filter(isUuid))];
    const ended = new Set<string>();
    if (ids.length) for (const row of await this.query(LOAD_FILE_ENDED_SQL, [ids])) ended.add(lower(String(row.nUDid)));
    const rows = list.map((r) => {
      const v = typeof r.jValues === 'string' ? JSON.parse(r.jValues) : (r.jValues ?? {});
      const results: any[] = Array.isArray(r.jResults) ? r.jResults : [];
      const nUDid = r.nUDid ?? v.nUDid ?? null;
      const failed = results.find((x) => ['refused', 'failed'].includes(x?.cResult));
      let state: string;
      if (failed) state = 'failed';
      else if (results.some((x) => ['applied', 'unchanged'].includes(x?.cResult))) state = 'filled';
      else if (results.some((x) => x?.cResult === 'skipped')) state = 'skipped';
      else if (r.cMatch === 'conflict') state = 'conflict';
      else if (!ACCEPTED.has(r.cDecision)) state = 'not-applied';
      else if (isUuid(nUDid) && ended.has(lower(nUDid))) state = 'no-file';
      else state = 'waiting';
      return {
        rowNo: Number(r.nRowno), relPath: v.relPath ?? null, nUDid, entryPath: r.cEntryPath ?? v.entryPath ?? null,
        match: r.cMatch ?? null, decision: r.cDecision ?? null, state,
        message: failed?.cMessage ?? results.find((x) => x?.cMessage)?.cMessage ?? null,
        values: v.values ?? {}, results,
      };
    });
    return {
      msg: 1,
      loadFile: {
        nLoadfileid: head.nLoadfileid, cName: head.cName, cStatus: head.cStatus, nRows: head.nRows, nReceived: head.nReceived,
        jMatch: head.jMatch ?? {}, jDecision: head.jDecision ?? {}, jApplied: head.jApplied ?? {},
        dCreateDt: head.dCreateDt ?? null, dConfirmDt: head.dConfirmDt ?? null,
      },
      // nResultTotal comes with each row; a page past the end has none, then the rows received.
      nPage, nPageSize, nTotal: Number(list[0]?.nResultTotal ?? head.nReceived ?? 0), rows,
    };
  }

  // ---- helpers

  private async caseAdmin(nCaseid: string, userId: string): Promise<boolean> {
    try {
      return await isCaseAdmin(this.db, nCaseid, userId);
    } catch {
      throw new ServiceUnavailableException('Could not check the rights on this case. Try again.');
    }
  }

  private async batch(nUPid: string): Promise<{ nCaseid: string; nSectionid: string | null; nUserid: string | null } | null> {
    const row = (await this.query(LOAD_FILE_BATCH_SQL, [nUPid]))[0];
    if (!row) return null;
    return {
      nCaseid: lower(String(row.nCaseid)), nSectionid: row.nSectionid ? lower(String(row.nSectionid)) : null,
      nUserid: row.nUserid ? lower(String(row.nUserid)) : null,
    };
  }

  private async readHeader(nUPid: string, strict: boolean): Promise<LoadFileHeader | null> {
    const row = (await this.query(LOAD_FILE_HEADER_SQL, [nUPid], strict))[0];
    if (!row || !isUuid(row.nLoadfileid)) return null;
    return {
      nLoadfileid: lower(row.nLoadfileid), nCaseid: lower(String(row.nCaseid)), nSectionid: row.nSectionid ? lower(String(row.nSectionid)) : null,
      nOwnerid: lower(String(row.nOwnerid)), cStatus: String(row.cStatus), cName: String(row.cName),
      cSha256: String(row.cSha256 ?? '').trim().toLowerCase(), nBytes: Number(row.nBytes), nRows: Number(row.nRows),
    };
  }

  /** The batch's load file for the documents being saved, kept headerTtlMs (none = kept too, so a batch without one costs one read). */
  private async cachedHeader(nUPid: string): Promise<LoadFileHeader | null> {
    const now = Date.now();
    const kept = this.headers.get(nUPid);
    if (kept && now - kept.at < this.headerTtlMs) return kept.header;
    const header = await this.readHeader(nUPid, false);
    if (this.headers.size > 500) this.headers.delete(this.headers.keys().next().value);
    this.headers.set(nUPid, { at: now, header });
    return header;
  }

  /** Rows of a read; a failed read is 503 on a route (strict) and an error (logged) on the save path. */
  private async query(sql: string, params: unknown[], strict = true): Promise<any[]> {
    let res: any;
    try {
      res = await this.db.rowQuery(sql, params);
    } catch (error) {
      if (strict) throw new ServiceUnavailableException(TRY_AGAIN);
      throw error;
    }
    if (!res?.success) {
      if (strict) throw new ServiceUnavailableException(TRY_AGAIN);
      throw new Error(String(res?.error?.message ?? res?.error ?? 'read failed'));
    }
    return Array.isArray(res.data) ? res.data : [];
  }

  private async callRaw(name: string, params: Record<string, unknown>): Promise<any> {
    try {
      const res = await this.db.executeRef(name, params);
      if (!res?.success) throw new Error('no answer');
      return res;
    } catch {
      throw new ServiceUnavailableException(TRY_AGAIN);
    }
  }

  /** A 17c procedure on the register path: msg 1 answered; a refusal is 403 (the person) or 409; a failure 503. */
  private async call(name: string, params: Record<string, unknown>): Promise<any> {
    const res = await this.callRaw(name, params);
    const refusal = refusalOf(res);
    if (refusal) {
      if (/^Only the person|access required/i.test(refusal)) throw new ForbiddenException(refusal);
      throw new ConflictException(refusal);
    }
    const row = firstRefRow(res);
    if (!row) throw new ServiceUnavailableException(TRY_AGAIN);
    return row;
  }

  /** One register at a time per batch in this process (the page sends its parts one after another). */
  private locked<T>(nUPid: string, work: () => Promise<T>): Promise<T> {
    const before = this.locks.get(nUPid) ?? Promise.resolve();
    const run = before.catch(() => undefined).then(work);
    const tail = run.catch(() => undefined);
    this.locks.set(nUPid, tail);
    void tail.then(() => { if (this.locks.get(nUPid) === tail) this.locks.delete(nUPid); });
    return run;
  }
}
