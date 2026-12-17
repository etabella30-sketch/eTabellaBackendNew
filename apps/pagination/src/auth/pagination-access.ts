import {
  BadRequestException,
  ForbiddenException,
  HttpException,
  Injectable,
  InternalServerErrorException,
  Logger,
  NestMiddleware,
} from '@nestjs/common';
import type { NextFunction, Request, Response } from 'express';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { DbService } from '@app/global/db/pg/db.service';
import { DOCS_SERVICE_KEYS, assertCaseKeys } from '@app/global/utility/module-permission/case-keys';

/**
 * Case rule for the pagination write routes (P-2, pagination report 2026-12-07): POST paginationdata/pagination,
 * /paginationNonPaginated and /stoppagination. Their SPs (et_pagination_generatedata, _generate_prefix,
 * _nonpaginate_filedata, _update_progress) act on the ids they are given in whatever case those are in, and the
 * stamping rewrites the PDFs in storage, so nothing runs unless:
 *  - every id the request names (case, section, folder, file, pagination task) is found and all of them are in ONE case;
 *  - the verified caller (the token's user that JwtMiddleware put in nMasterid, never a client value) is an active
 *    global admin, or holds the Case Admin role on that case.
 * Refusals: 400 when no id is named or an id is not a uuid; 403 otherwise; 500 when the look-up fails (fail closed).
 */

const logger = new Logger('PaginationAccess');

type RowDb = Pick<DbService, 'rowQuery'>;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const NIL_UUID = '00000000-0000-0000-0000-000000000000';

export const PAGINATION_CASE_INVALID = () => ({ msg: -1, value: 'Invalid case or pagination id.' });
export const PAGINATION_CASE_REFUSED = () => ({ msg: -1, value: 'Case Admin rights required' });
export const PAGINATION_CASE_CHECK_FAILED = () => ({ msg: -1, value: 'Could not check access to this case.' });

/**
 * One look-up. $1 caller, $2 nCaseid, $3 nSectionid, $4 nBundleid, $5 nBundledetailid, $6 nPtaskid (null when not
 * named), $7 the Case Admin role id. Returns the case each named id is in (null when not found), the distinct cases
 * found ("aCases"), whether the caller is an active global admin ("bAdmin") and whether the caller holds the Case
 * Admin role on one of those cases ("bCaseAdmin"; only read when "aCases" holds exactly one case).
 */
export const PAGINATION_ACCESS_SQL = `
WITH r AS (
    SELECT
        (SELECT c."nCaseid" FROM "CaseMaster" c WHERE c."nCaseid" = $2::uuid) AS "nCaseCase",
        (SELECT s."nCaseid" FROM "SectionMaster" s WHERE s."nSectionid" = $3::uuid) AS "nSectionCase",
        (SELECT s."nCaseid" FROM "BundleMaster" bm JOIN "SectionMaster" s ON s."nSectionid" = bm."nSectionid"
          WHERE bm."nBundleid" = $4::uuid) AS "nBundleCase",
        (SELECT s."nCaseid" FROM "BundleDetail" bd JOIN "SectionMaster" s ON s."nSectionid" = bd."nSectionid"
          WHERE bd."nBundledetailid" = $5::uuid) AS "nFileCase",
        (SELECT p."nCaseid" FROM "Paginationtask" p WHERE p."nPtaskid" = $6::uuid) AS "nTaskCase"
), c AS (
    SELECT DISTINCT x."nCaseid"
    FROM r, unnest(ARRAY[r."nCaseCase", r."nSectionCase", r."nBundleCase", r."nFileCase", r."nTaskCase"]) AS x("nCaseid")
    WHERE x."nCaseid" IS NOT NULL
)
SELECT r."nCaseCase"::text AS "nCaseCase",
       r."nSectionCase"::text AS "nSectionCase",
       r."nBundleCase"::text AS "nBundleCase",
       r."nFileCase"::text AS "nFileCase",
       r."nTaskCase"::text AS "nTaskCase",
       ARRAY(SELECT c."nCaseid"::text FROM c) AS "aCases",
       EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
       EXISTS (
           SELECT 1
           FROM c
           JOIN "TeamRelation" tr ON tr."nCaseid" = c."nCaseid" AND tr."nUserid" = $1::uuid AND tr."nRoleid" = $7::uuid
           JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A'
       ) AS "bCaseAdmin"
FROM r
`;

/** The ids a pagination request can name. */
export interface PaginationTargets {
  nCaseid?: unknown;
  nSectionid?: unknown;
  nBundleid?: unknown;
  nBundledetailid?: unknown;
  nPtaskid?: unknown;
}

export interface PaginationAccess {
  /** The one case every named id is in (lower case). */
  nCaseid: string;
  /** The caller is an active global admin. */
  bAdmin: boolean;
}

const INVALID = Symbol('invalid-id');

/** absent, '', 0, '0', 'null', 'undefined' and the nil uuid are "not named"; anything else must be a uuid. */
function optionalId(value: unknown): string | null | typeof INVALID {
  if (value === undefined || value === null || value === '' || value === 0 || value === '0'
    || value === 'null' || value === 'undefined') {
    return null;
  }
  if (typeof value !== 'string' || !UUID_RE.test(value)) return INVALID;
  const id = value.toLowerCase();
  return id === NIL_UUID ? null : id;
}

const invalid = () => new BadRequestException(PAGINATION_CASE_INVALID());
const refused = () => new ForbiddenException(PAGINATION_CASE_REFUSED());
const checkFailed = () => new InternalServerErrorException(PAGINATION_CASE_CHECK_FAILED());

/** 400 / 403 / 500 as described above; otherwise the case and whether the caller is a global admin. */
export async function assertPaginationAccess(
  db: RowDb,
  nMasterid: unknown,
  targets: PaginationTargets,
): Promise<PaginationAccess> {
  const ids = {
    nCaseid: optionalId(targets.nCaseid),
    nSectionid: optionalId(targets.nSectionid),
    nBundleid: optionalId(targets.nBundleid),
    nBundledetailid: optionalId(targets.nBundledetailid),
    nPtaskid: optionalId(targets.nPtaskid),
  };
  const values = Object.values(ids);
  if (values.some((v) => v === INVALID)) throw invalid();
  if (!values.some((v) => v !== null)) throw invalid();
  if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)) throw refused();

  let res: any;
  try {
    res = await db.rowQuery(PAGINATION_ACCESS_SQL, [
      nMasterid, ids.nCaseid, ids.nSectionid, ids.nBundleid, ids.nBundledetailid, ids.nPtaskid, CASE_ADMIN_ROLE_ID,
    ]);
  } catch (error) {
    res = { success: false, error };
  }
  const row = res?.success && Array.isArray(res.data) ? res.data[0] : undefined;
  if (!row) {
    logger.error(`pagination access look-up failed: ${res?.error?.message ?? res?.error ?? 'no row'}`);
    throw checkFailed();
  }

  // Every id named must be found, and all of them in the same single case.
  const found: unknown[] = [];
  if (ids.nCaseid !== null) found.push(row.nCaseCase);
  if (ids.nSectionid !== null) found.push(row.nSectionCase);
  if (ids.nBundleid !== null) found.push(row.nBundleCase);
  if (ids.nBundledetailid !== null) found.push(row.nFileCase);
  if (ids.nPtaskid !== null) found.push(row.nTaskCase);
  const aCases: unknown[] = Array.isArray(row.aCases) ? row.aCases : [];
  if (found.some((c) => typeof c !== 'string' || !c) || aCases.length !== 1 || typeof aCases[0] !== 'string') throw refused();
  const theCase = (aCases[0] as string).toLowerCase();
  if (found.some((c) => (c as string).toLowerCase() !== theCase)) throw refused();

  const bAdmin = row.bAdmin === true;
  if (!bAdmin && row.bCaseAdmin !== true) throw refused();
  return { nCaseid: theCase, bAdmin };
}

/**
 * Runs assertPaginationAccess before the route, then (Documents card S2, owner D4 (a)) View case and Paginate for a
 * Case Admin (a global admin is not asked). Must sit after JwtMiddleware, which sets body.nMasterid from the token
 * (overwriting any client value). Answers with the status and body of the refusal; next() only on success.
 */
@Injectable()
export class PaginationCaseAdminMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) { }

  async use(req: Request, res: Response, next: NextFunction): Promise<void> {
    const src: any = (['POST', 'PUT', 'PATCH', 'DELETE'].includes(req.method) ? req.body : req.query) ?? {};
    try {
      const access = await assertPaginationAccess(this.db, src.nMasterid, src);
      // Documents card S2 (owner D4 (a)): a Case Admin also needs View case and Paginate on in the case.
      if (!access.bAdmin) await assertCaseKeys(this.db, access.nCaseid, src.nMasterid, [DOCS_SERVICE_KEYS.PAGINATE]);
    } catch (error) {
      const http = error instanceof HttpException ? error : checkFailed();
      res.status(http.getStatus()).json(http.getResponse());
      return;
    }
    next();
  }
}
