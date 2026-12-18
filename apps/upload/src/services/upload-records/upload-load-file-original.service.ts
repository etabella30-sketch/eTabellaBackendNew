import {
  BadRequestException, ConflictException, ForbiddenException, Injectable, NotFoundException, PayloadTooLargeException,
  ServiceUnavailableException, UnsupportedMediaTypeException,
} from '@nestjs/common';
import { createHash } from 'crypto';
import { Readable } from 'stream';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { assertUploadAllowed, dbModulePermissionReader } from '@app/global/utility/module-permission/module-permission';
import { UploadCaller, assertUploadCaseAccess, assertUploadWithinLimit, isUuid } from '../../auth/upload-access';
import { UploadRecordsService, firstRefRow } from './upload-records.service';
import { LOAD_FILE_BATCH_SQL } from './upload-load-file.service';
import {
  LOAD_FILE_ORIGINAL_KEY_RE, LOAD_FILE_ORIGINAL_MAX_BYTES, ORIGINAL_CONTENT_TYPES, OriginalType, checkOriginalContent,
  cleanOriginalName, loadFileOriginalKey, otherExtension,
} from './load-file-original';
import { LoadFileOriginalStorage } from './load-file-original.storage';

/**
 * Original load file (owner decision D1, 2026-12-18; migration 18a). Behind UPLOAD_RECORDS_ENABLED (404 while off).
 *
 *  keep      POST upload/load-file-original           the person who started the batch, in a case they may upload
 *                                                     to, gives the Excel / CSV whose rows the server took (17c): one
 *                                                     .xlsx / .csv of at most 25 MB, content checked. Stored once in
 *                                                     the bucket at cases/<case>/uploads/<batch>/load-file/<uuid>.<type>
 *                                                     (et_upload_loadfile_original_add, then _stored). The same file
 *                                                     sent again stores nothing new.
 *  list      GET  upload/load-file-original/list      the stored originals of a batch, without their keys.
 *  download  GET  upload/load-file-original/download  one original, streamed through the server.
 *            Both: a Case Admin of the case or a Super Admin (owner: the rule of the server-side filling).
 *
 * The bucket key never leaves the server. Nothing here deletes or writes over a row or an object.
 */

export const ORIGINAL_NOT_STARTER = 'Only the person who started this upload can give its original load file.';
export const ORIGINAL_NOT_ADMIN = 'Only a Case Admin of this case or a Super Admin can see the original load file.';
const TRY_AGAIN = 'The original load file could not be kept. Try again.';
const NOT_READ = 'The original load file could not be read. Try again.';

export interface LoadFileOriginalKeepReq {
  nCaseid?: unknown;
  nUPid?: unknown;
  /** The name as the person had it (UTF-8; the file part's own name is read as Latin-1 by multer). */
  fileName?: unknown;
}

export interface LoadFileOriginalQueryReq {
  nCaseid?: unknown;
  nUPid?: unknown;
  nOriginalid?: unknown;
}

/** The file multer handed over (hashingMemoryStorage: buffer, size, sha256). */
export interface OriginalUpload {
  originalname?: string;
  buffer?: Buffer;
  size?: number;
  sha256?: string;
}

export interface OriginalSummary {
  nOriginalid: string;
  nLoadfileid: string | null;
  nVersion: number | null;
  cName: string;
  cType: OriginalType;
  nBytes: number;
  cSha256: string;
  dStoredDt: string | null;
}

export interface OriginalDownload {
  stream: Readable;
  length: number | null;
  cName: string;
  contentType: string;
}

function lower(id: string): string {
  return id.toLowerCase();
}

@Injectable()
export class UploadLoadFileOriginalService {
  private readonly locks = new Map<string, Promise<unknown>>();

  constructor(
    private readonly db: DbService,
    private readonly gate: CaseAccessGateService,
    private readonly records: UploadRecordsService,
    private readonly storage: LoadFileOriginalStorage,
  ) { }

  // ---- POST upload/load-file-original

  async keep(file: OriginalUpload | undefined, body: LoadFileOriginalKeepReq, caller: UploadCaller): Promise<Record<string, unknown>> {
    if (!this.records?.enabled) throw new NotFoundException();
    if (!isUuid(body?.nCaseid) || !isUuid(body?.nUPid)) throw new BadRequestException('A case and an upload batch are required.');
    const nCaseid = lower(body.nCaseid);
    const nUPid = lower(body.nUPid);
    if (!file || !Buffer.isBuffer(file.buffer)) throw new BadRequestException('Choose the original load file.');
    const size = Number(file.size ?? file.buffer.length);
    if (size > LOAD_FILE_ORIGINAL_MAX_BYTES || file.buffer.length > LOAD_FILE_ORIGINAL_MAX_BYTES) {
      throw new PayloadTooLargeException('The original load file is larger than 25 MB.');
    }
    if (!file.buffer.length || size !== file.buffer.length) throw new BadRequestException('The original load file is empty.');
    const rawName = typeof body.fileName === 'string' && body.fileName.trim() ? body.fileName : file.originalname;
    const name = cleanOriginalName(rawName);
    if (!name) {
      if (otherExtension(rawName) && !/[/\\]/.test(String(rawName))) {
        throw new UnsupportedMediaTypeException('An original load file must be .xlsx or .csv.');
      }
      throw new BadRequestException('The load file name must be the name of an .xlsx or .csv file (at most 260 characters).');
    }
    const refusal = await checkOriginalContent(file.buffer, name.cType);
    if (refusal) {
      if (/empty/i.test(refusal)) throw new BadRequestException(refusal);
      throw new UnsupportedMediaTypeException(refusal);
    }
    const cSha256 = typeof file.sha256 === 'string' && /^[0-9a-f]{64}$/.test(file.sha256)
      ? file.sha256 : createHash('sha256').update(file.buffer).digest('hex');

    const userId = caller?.userId;
    // The rule of the other upload routes: the case (with the batch), the access limit, the upload permission. Then
    // the batch's starter (et_upload_loadfile_original_add checks it again, with a load file of this content).
    await assertUploadCaseAccess(this.db, userId, { nCaseid, nUPids: [nUPid] });
    await assertUploadWithinLimit(this.gate, this.db, userId, { nCaseid });
    await assertUploadAllowed(dbModulePermissionReader(this.db), userId, nCaseid);
    const batch = await this.batch(nUPid);
    if (!batch || batch.nCaseid !== nCaseid) throw new ForbiddenException('You are not permitted to use this case');
    if (batch.nUserid !== lower(String(userId))) throw new ForbiddenException(ORIGINAL_NOT_STARTER);

    const me = lower(String(userId));
    return this.locked(nUPid, async () => {
      const row = await this.call('upload_loadfile_original_add', {
        nMasterid: me, nCaseid, nUPid, cName: name.cName, cType: name.cType, nBytes: file.buffer!.length, cSha256,
        cKey: loadFileOriginalKey(nCaseid, nUPid, name.cType),
      });
      const nOriginalid = String(row.nOriginalid ?? '');
      const cKey = String(row.cKey ?? '');
      if (!isUuid(nOriginalid) || !LOAD_FILE_ORIGINAL_KEY_RE.test(cKey)
        || !cKey.startsWith(`cases/${nCaseid}/uploads/${nUPid}/load-file/`)) {
        throw new ServiceUnavailableException(TRY_AGAIN);
      }
      const answer = { msg: 1, nOriginalid: lower(nOriginalid), cName: name.cName, nBytes: file.buffer!.length, cSha256 };
      if (row.cStatus === 'stored') return { ...answer, bAlready: true };
      const put = await this.storage.putOnce(cKey, file.buffer!, ORIGINAL_CONTENT_TYPES[name.cType]);
      await this.call('upload_loadfile_original_stored', {
        nMasterid: me, nOriginalid: lower(nOriginalid), nBytes: file.buffer!.length, cVersion: put.version,
      });
      return { ...answer, bAlready: false };
    });
  }

  // ---- GET upload/load-file-original/list

  async list(query: LoadFileOriginalQueryReq, caller: UploadCaller, isSuperAdmin: boolean): Promise<{ msg: 1; originals: OriginalSummary[] }> {
    const { nCaseid, nUPid, me } = await this.adminOf(query, caller, isSuperAdmin);
    const res = await this.callRaw('upload_loadfile_original_list', { nMasterid: me, nCaseid, nUPid });
    const rows = refRows(res);
    const refused = rows.find((r) => Number(r?.msg) !== 1);
    if (refused) throw new ForbiddenException(String(refused.value ?? ORIGINAL_NOT_ADMIN));
    return {
      msg: 1,
      originals: rows.map((r) => ({
        nOriginalid: lower(String(r.nOriginalid)), nLoadfileid: r.nLoadfileid ? lower(String(r.nLoadfileid)) : null,
        nVersion: r.nVersion === null || r.nVersion === undefined ? null : Number(r.nVersion),
        cName: String(r.cName), cType: r.cType === 'csv' ? 'csv' : 'xlsx', nBytes: Number(r.nBytes),
        cSha256: String(r.cSha256 ?? '').trim().toLowerCase(),
        dStoredDt: r.dStoredDt ? new Date(r.dStoredDt).toISOString() : null,
      })),
    };
  }

  // ---- GET upload/load-file-original/download

  async download(query: LoadFileOriginalQueryReq, caller: UploadCaller, isSuperAdmin: boolean): Promise<OriginalDownload> {
    const named = query?.nOriginalid;
    if (named !== undefined && named !== null && named !== '' && !isUuid(named)) {
      throw new BadRequestException('The original load file id is not valid.');
    }
    const { nCaseid, nUPid, me } = await this.adminOf(query, caller, isSuperAdmin);
    const res = await this.callRaw('upload_loadfile_original_open', {
      nMasterid: me, nCaseid, nUPid, nOriginalid: isUuid(named) ? lower(named) : null,
    });
    const row = firstRefRow(res);
    if (!row) throw new ServiceUnavailableException(NOT_READ);
    if (Number(row.msg) !== 1) {
      const value = String(row.value ?? 'Refused.');
      if (/not found/i.test(value)) throw new NotFoundException(value);
      throw new ForbiddenException(value);
    }
    const cKey = String(row.cKey ?? '');
    if (!LOAD_FILE_ORIGINAL_KEY_RE.test(cKey) || !cKey.startsWith(`cases/${nCaseid}/uploads/${nUPid}/load-file/`)) {
      throw new ServiceUnavailableException(NOT_READ);
    }
    const cType: OriginalType = row.cType === 'csv' ? 'csv' : 'xlsx';
    const opened = await this.storage.open(cKey);
    return { stream: opened.stream, length: opened.length, cName: String(row.cName ?? `load-file.${cType}`), contentType: ORIGINAL_CONTENT_TYPES[cType] };
  }

  // ---- helpers

  /** list / download: ids, then Case Admin of the case or Super Admin, then the case with the batch and the limit. */
  private async adminOf(query: LoadFileOriginalQueryReq, caller: UploadCaller, isSuperAdmin: boolean)
    : Promise<{ nCaseid: string; nUPid: string; me: string }> {
    if (!this.records?.enabled) throw new NotFoundException();
    if (!isUuid(query?.nCaseid) || !isUuid(query?.nUPid)) throw new BadRequestException('A case and an upload batch are required.');
    const nCaseid = lower(query.nCaseid);
    const nUPid = lower(query.nUPid);
    const userId = caller?.userId;
    if (!isUuid(userId)) throw new ForbiddenException(ORIGINAL_NOT_ADMIN);
    if (!isSuperAdmin && !(await this.caseAdmin(nCaseid, userId))) throw new ForbiddenException(ORIGINAL_NOT_ADMIN);
    await assertUploadCaseAccess(this.db, userId, { nCaseid, nUPids: [nUPid] });
    await assertUploadWithinLimit(this.gate, this.db, userId, { nCaseid }, isSuperAdmin);
    return { nCaseid, nUPid, me: lower(userId) };
  }

  private async caseAdmin(nCaseid: string, userId: string): Promise<boolean> {
    try {
      return await isCaseAdmin(this.db, nCaseid, userId);
    } catch {
      throw new ServiceUnavailableException('Could not check the rights on this case. Try again.');
    }
  }

  private async batch(nUPid: string): Promise<{ nCaseid: string; nUserid: string | null } | null> {
    let res: any;
    try {
      res = await this.db.rowQuery(LOAD_FILE_BATCH_SQL, [nUPid]);
    } catch {
      throw new ServiceUnavailableException(TRY_AGAIN);
    }
    if (!res?.success) throw new ServiceUnavailableException(TRY_AGAIN);
    const row = Array.isArray(res.data) ? res.data[0] : null;
    if (!row) return null;
    return { nCaseid: lower(String(row.nCaseid)), nUserid: row.nUserid ? lower(String(row.nUserid)) : null };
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

  /** A write procedure: msg 1 answered; a refusal is 403 (the person, the case) or 409; a failure 503. */
  private async call(name: string, params: Record<string, unknown>): Promise<any> {
    const res = await this.callRaw(name, params);
    const row = firstRefRow(res);
    if (!row) throw new ServiceUnavailableException(TRY_AGAIN);
    if (Number(row.msg) !== 1) {
      const value = String(row.value ?? 'Refused.');
      if (/^Only the person|access required/i.test(value)) throw new ForbiddenException(value);
      throw new ConflictException(value);
    }
    return row;
  }

  /** One original at a time per batch in this process (the database locks the batch too). */
  private locked<T>(nUPid: string, work: () => Promise<T>): Promise<T> {
    const before = this.locks.get(nUPid) ?? Promise.resolve();
    const run = before.catch(() => undefined).then(work);
    const tail = run.catch(() => undefined);
    this.locks.set(nUPid, tail);
    void tail.then(() => { if (this.locks.get(nUPid) === tail) this.locks.delete(nUPid); });
    return run;
  }
}

/** Every row of a procedure's cursor (executeRef answers data: [rows]). */
function refRows(res: any): any[] {
  const data = res?.data;
  if (!Array.isArray(data)) return [];
  const rows = Array.isArray(data[0]) ? data[0] : data;
  return rows.filter((r: unknown) => r && typeof r === 'object');
}
