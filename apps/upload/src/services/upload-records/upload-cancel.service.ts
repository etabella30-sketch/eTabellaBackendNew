import { BadRequestException, ForbiddenException, Injectable, NotFoundException, ServiceUnavailableException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { assertUploadAllowed, dbModulePermissionReader } from '@app/global/utility/module-permission/module-permission';
import { UploadCaller, assertUploadCaseAccess, assertUploadWithinLimit, isUuid } from '../../auth/upload-access';
import { UploadRecordsService } from './upload-records.service';

/** Most upload files one cancel request may name (the page sends larger lists in several requests). */
export const CANCEL_FILES_MAX = 5000;
const CANCEL_SOURCES = ['upload-page', 'processes'] as const;
type CancelSource = typeof CANCEL_SOURCES[number];

export interface CancelRemainingReq {
  nCaseid: string;
  nUPid: string;
  /** The upload files to cancel; absent = every file of the batch not yet saved (chosen on the server). */
  jUDids?: string[];
  cReason?: string | null;
  cSource?: CancelSource;
}

export interface CancelRemainingRes {
  msg: 1;
  value: string;
  nMarked: number;
  nSaved: number;
  nAlready: number;
  nOther: number;
  /** ZIPs of the scope still unpacking that were told to stop. */
  nUnpacking: number;
}

/** The batch's files not yet saved (status 'F'), from that batch only. */
export const OPEN_FILES_SQL = `SELECT ud."nUDid"::text AS "nUDid" FROM "UploadDetail" ud
 WHERE ud."nUPid" = $1::uuid AND ud."cStatus" = 'F' ORDER BY ud."nUDid"`;

/**
 * ZIPs of the batch (all of them when $2 is NULL, else those named) whose unpacking job has not ended
 * (JobMaster status NULL or 'P'; 'C' done, 'F' failed).
 */
export const UNPACKING_ZIPS_SQL = `SELECT ud."nUDid"::text AS "nUDid", j."nJobid"::text AS "nJobid"
  FROM "UploadDetail" ud JOIN "JobMaster" j ON j."nUDid" = ud."nUDid"
 WHERE ud."nUPid" = $1::uuid AND ($2::uuid[] IS NULL OR ud."nUDid" = ANY($2::uuid[]))
   AND upper(COALESCE(ud."cType", '')) = 'ZIP' AND COALESCE(j."cStatus", 'P') = 'P'`;

/**
 * Upload records 2026-12-17, "Cancel remaining upload" (PLAN 5, D5; et_upload_mark_ended, migration 17d). Only when
 * UPLOAD_RECORDS_ENABLED is on (404 otherwise). Never deletes anything: files not yet saved are marked cancelled
 * (their parts are left for the cleaner), saved documents are never touched, a ZIP still unpacking stops at its next
 * entry and keeps what it saved.
 */
@Injectable()
export class UploadCancelService {
  constructor(
    private readonly db: DbService,
    private readonly gate: CaseAccessGateService,
    private readonly records: UploadRecordsService,
  ) { }

  async cancelRemaining(body: CancelRemainingReq, caller: UploadCaller): Promise<CancelRemainingRes> {
    if (!this.records?.enabled) throw new NotFoundException();
    const req = this.validate(body);
    const userId = caller?.userId;
    // The rule of the other upload routes: the case (and the batch and every file named in it), the access limit, the
    // upload permission. The procedure then allows only the batch's starter, a Case Admin or an administrator.
    await assertUploadCaseAccess(this.db, userId, {
      nCaseid: req.nCaseid, nUPids: [req.nUPid], ...(req.jUDids ? { nUDids: req.jUDids } : {}),
    });
    await assertUploadWithinLimit(this.gate, this.db, userId, { nCaseid: req.nCaseid });
    await assertUploadAllowed(dbModulePermissionReader(this.db), userId, req.nCaseid);

    const scope = req.jUDids ?? await this.openFiles(req.nUPid);
    const zips = await this.unpackingZips(req.nUPid, req.jUDids);
    // A ZIP still unpacking is saved ('C'): the procedure leaves it as it is (counted as saved) but still decides, for it
    // too, who may cancel. Its unpacking is stopped only once the procedure said yes.
    const ids = [...new Set([...scope, ...zips.map((z) => z.nUDid)])];
    let counts = { nMarked: 0, nSaved: 0, nAlready: 0, nOther: 0 };
    if (ids.length) {
      const answer = await this.records.markEnded({
        cEnd: 'cancelled', nCaseid: req.nCaseid, nUPid: req.nUPid, nMasterid: userId, cSource: req.cSource,
        cReason: req.cReason, jUDids: ids,
      });
      if (answer.ok !== true) {
        if (answer.refusal) throw new ForbiddenException(answer.refusal);
        throw new ServiceUnavailableException('The upload could not be cancelled. Try again.');
      }
      counts = { nMarked: answer.nMarked, nSaved: answer.nSaved, nAlready: answer.nAlready, nOther: answer.nOther };
    }
    const nUnpacking = await this.stopUnpacking(req, userId, zips);
    return {
      msg: 1,
      value: `${counts.nMarked} file(s) cancelled. ${counts.nSaved} already saved stay in the case.`,
      ...counts,
      nUnpacking,
    };
  }

  private validate(body: CancelRemainingReq): Required<Omit<CancelRemainingReq, 'jUDids'>> & { jUDids: string[] | null; cReason: string | null } {
    const bad = (message: string) => new BadRequestException(message);
    if (!isUuid(body?.nCaseid) || !isUuid(body?.nUPid)) throw bad('A case and an upload batch are required');
    const cSource = body.cSource ?? 'upload-page';
    if (!CANCEL_SOURCES.includes(cSource as CancelSource)) throw bad('Unknown source');
    const reason = body.cReason ?? null;
    if (reason !== null && (typeof reason !== 'string' || reason.length > 500)) throw bad('The reason is at most 500 characters');
    let jUDids: string[] | null = null;
    if (body.jUDids !== undefined && body.jUDids !== null) {
      if (!Array.isArray(body.jUDids) || !body.jUDids.length || body.jUDids.length > CANCEL_FILES_MAX) {
        throw bad(`Name 1 to ${CANCEL_FILES_MAX} upload files, or none for the whole batch`);
      }
      const seen = new Set<string>();
      for (const id of body.jUDids) {
        if (!isUuid(id)) throw bad('Not an upload file id');
        seen.add(id.toLowerCase());
      }
      jUDids = [...seen];
    }
    return {
      nCaseid: body.nCaseid.toLowerCase(), nUPid: body.nUPid.toLowerCase(), cSource: cSource as CancelSource,
      cReason: reason && reason.trim() ? reason.trim() : null, jUDids,
    };
  }

  private async openFiles(nUPid: string): Promise<string[]> {
    const res = await this.db.rowQuery(OPEN_FILES_SQL, [nUPid]);
    if (!res?.success) throw new ServiceUnavailableException('The upload could not be cancelled. Try again.');
    return (res.data ?? []).map((row: any) => String(row.nUDid));
  }

  /** ZIPs of the scope (the batch when `jUDids` is null) whose unpacking has not ended. */
  private async unpackingZips(nUPid: string, jUDids: string[] | null): Promise<{ nUDid: string; nJobid: string }[]> {
    const res = await this.db.rowQuery(UNPACKING_ZIPS_SQL, [nUPid, jUDids]);
    if (!res?.success) throw new ServiceUnavailableException('The upload could not be cancelled. Try again.');
    return (res.data ?? []).map((row: any) => ({ nUDid: String(row.nUDid), nJobid: String(row.nJobid) }));
  }

  /** ZIPs of the scope still unpacking get a 'cancelled' audit row (step 'unpacking'): UnzipProcessor stops on it. */
  private async stopUnpacking(req: { nCaseid: string; nUPid: string; cSource: CancelSource; cReason: string | null }, userId: string,
    zips: { nUDid: string; nJobid: string }[]): Promise<number> {
    if (!zips.length) return 0;
    const ok = await this.records.audit({ nCaseid: req.nCaseid, nUPid: req.nUPid },
      zips.map((z) => ({ cAction: 'cancelled' as const, nUDid: z.nUDid, jDetails: { step: 'unpacking', nJobid: z.nJobid, cReason: req.cReason } })),
      { nMasterid: userId, cSource: req.cSource });
    return ok ? zips.length : 0;
  }
}
