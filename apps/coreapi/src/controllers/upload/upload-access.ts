import { BadRequestException, ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import type { DbService } from '@app/global/db/pg/db.service';

/**
 * Case rule for coreapi's /upload routes (SEC-U1). The stored procedures behind them (et_upload_checkduplicacy,
 * et_upload_replacefile, et_upload_clearcompletes, et_upload_get*detail, et_upload_report_*, et_ocr_data) check no
 * TeamRelation and act on the ids they are given whatever case those are in, so the controller works the case out
 * first and runs nothing unless:
 *  - every id the request names (case, section, bundle(s), upload session, upload row) is found and all of them are
 *    in ONE case (the rule of the upload app's assertUploadCaseAccess);
 *  - the verified caller (the token's user, never a body value) is an active global admin or holds an active
 *    TeamRelation row of that case on an active account (the rule of KEY_CASE_ACCESS_SQL, G2).
 * Refusals: 400 when a required id is missing or an id is not a uuid; 403 with the case-access body caseactivity
 * and the e-mail routes answer; 500 when the look-up fails (fail closed).
 */

const logger = new Logger('UploadRouteAccess');

type RowDb = Pick<DbService, 'rowQuery'>;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const NIL_UUID = '00000000-0000-0000-0000-000000000000';

/** Reply bodies: the 403 is the one GET caseactivity/download and the e-mail routes answer. */
export const UPLOAD_CASE_INVALID = () => ({ msg: -1, value: 'Invalid case or upload id.' });
export const UPLOAD_CASE_REFUSED = () => ({ msg: -1, value: 'Case access required' });
export const UPLOAD_CASE_CHECK_FAILED = () => ({ msg: -1, value: 'Could not check access to this case.' });

/**
 * One look-up ($1 caller, $2 nCaseid, $3 nSectionid, $4 bundle ids, $5 nUPid, $6 nUDid; nulls and an empty list for
 * ids the request does not name): the case each named id is in (null when the id is not found; "aBundleCases" has
 * one entry per bundle id, in order), the distinct cases found ("aCases"), whether the caller is an active global
 * admin ("bAdmin"), and whether the caller holds an active TeamRelation row, on an active account, of one of those
 * cases ("bMember"; only read when "aCases" holds exactly one case).
 */
export const UPLOAD_ROUTE_ACCESS_SQL = `
WITH r AS (
    SELECT
        (SELECT c."nCaseid" FROM "CaseMaster" c WHERE c."nCaseid" = $2::uuid) AS "nCaseCase",
        (SELECT s."nCaseid" FROM "SectionMaster" s WHERE s."nSectionid" = $3::uuid) AS "nSectionCase",
        ARRAY(
            SELECT s."nCaseid"
            FROM unnest($4::uuid[]) WITH ORDINALITY AS b("id", "n")
            LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."id"
            LEFT JOIN "SectionMaster" s ON s."nSectionid" = bm."nSectionid"
            ORDER BY b."n"
        ) AS "aBundleCases",
        (SELECT um."nCaseid" FROM "UploadMaster" um WHERE um."nUPid" = $5::uuid) AS "nUploadCase",
        (SELECT um."nCaseid" FROM "UploadDetail" ud JOIN "UploadMaster" um ON um."nUPid" = ud."nUPid" WHERE ud."nUDid" = $6::uuid) AS "nUploadRowCase"
), c AS (
    SELECT DISTINCT x."nCaseid"
    FROM r, unnest(ARRAY[r."nCaseCase", r."nSectionCase", r."nUploadCase", r."nUploadRowCase"] || r."aBundleCases") AS x("nCaseid")
    WHERE x."nCaseid" IS NOT NULL
)
SELECT r."nCaseCase"::text AS "nCaseCase",
       r."nSectionCase"::text AS "nSectionCase",
       r."aBundleCases"::text[] AS "aBundleCases",
       r."nUploadCase"::text AS "nUploadCase",
       r."nUploadRowCase"::text AS "nUploadRowCase",
       ARRAY(SELECT c."nCaseid"::text FROM c) AS "aCases",
       EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
       EXISTS (
           SELECT 1
           FROM c
           JOIN "TeamRelation" tr ON tr."nCaseid" = c."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'
           JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A'
       ) AS "bMember"
FROM r
`;

/** The ids a request names; bundle ids are a list (checkduplicacy's tree names bundles too). */
export interface UploadRouteTargets {
    nCaseid?: unknown;
    nSectionid?: unknown;
    nBundleids?: readonly unknown[];
    nUPid?: unknown;
    nUDid?: unknown;
}

/** The id(s) a route cannot do without: missing → 400. */
export type UploadRouteRequired = 'nCaseid' | 'nSectionid' | 'nBundleid' | 'nUPid' | 'nUDid';

export interface UploadRouteAccess {
    /** The one case every named id is in (lower case). */
    nCaseid: string;
    /** The caller is an active global admin (the SQL's answer). */
    bAdmin: boolean;
}

const INVALID = Symbol('invalid-id');
type OptionalId = string | null | typeof INVALID;

/**
 * An optional id the way IsItUUID and the SPs read it: absent, '', 0, '0', 'null', 'undefined' and the nil uuid are
 * "none"; anything else must be a uuid.
 */
export function optionalUploadId(value: unknown): OptionalId {
    if (value === undefined || value === null || value === '' || value === 0 || value === '0'
        || value === 'null' || value === 'undefined') {
        return null;
    }
    if (typeof value !== 'string' || !UUID_RE.test(value)) return INVALID;
    const id = value.toLowerCase();
    return id === NIL_UUID ? null : id;
}

/**
 * The bundle ids inside checkduplicacy's `d` (a JSON text of rows `[id, parentId, name, isFolder, nBundleid,
 * nParentBundleid, size, type]`, read by et_upload_checkduplicacy as `ar->>4` and `ar->>5`). null when `d` is not a
 * JSON list of lists, or a bundle id in it is not a uuid (or one of the "none" values).
 */
export function bundleIdsOfTree(d: unknown): string[] | null {
    if (typeof d !== 'string') return null;
    let rows: unknown;
    try {
        rows = JSON.parse(d);
    } catch {
        return null;
    }
    if (!Array.isArray(rows)) return null;
    const ids: string[] = [];
    for (const row of rows) {
        if (!Array.isArray(row)) return null;
        for (const value of [row[4], row[5]]) {
            const id = optionalUploadId(value);
            if (id === INVALID) return null;
            if (id !== null && !ids.includes(id)) ids.push(id);
        }
    }
    return ids;
}

const invalid = () => new BadRequestException(UPLOAD_CASE_INVALID());
const refused = () => new ForbiddenException(UPLOAD_CASE_REFUSED());
const checkFailed = () => new InternalServerErrorException(UPLOAD_CASE_CHECK_FAILED());

/**
 * 400 / 403 / 500 as described at the top of this file; otherwise the case and whether the caller is an admin. Call
 * it before the route's service: nothing has run when it throws.
 */
export async function assertUploadRouteAccess(
    db: RowDb,
    nMasterid: unknown,
    targets: UploadRouteTargets,
    required: readonly UploadRouteRequired[],
): Promise<UploadRouteAccess> {
    const nCaseid = optionalUploadId(targets.nCaseid);
    const nSectionid = optionalUploadId(targets.nSectionid);
    const nUPid = optionalUploadId(targets.nUPid);
    const nUDid = optionalUploadId(targets.nUDid);
    const bundles: string[] = [];
    let badBundle = false;
    for (const value of targets.nBundleids ?? []) {
        const id = optionalUploadId(value);
        if (id === INVALID) badBundle = true;
        else if (id !== null && !bundles.includes(id)) bundles.push(id);
    }
    if (nCaseid === INVALID || nSectionid === INVALID || nUPid === INVALID || nUDid === INVALID || badBundle) throw invalid();
    const present: Record<UploadRouteRequired, boolean> = {
        nCaseid: nCaseid !== null, nSectionid: nSectionid !== null, nBundleid: bundles.length > 0, nUPid: nUPid !== null, nUDid: nUDid !== null,
    };
    if (required.some((key) => !present[key])) throw invalid();
    if (!Object.values(present).some(Boolean)) throw invalid();
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)) throw refused();

    let res: any;
    try {
        res = await db.rowQuery(UPLOAD_ROUTE_ACCESS_SQL, [nMasterid, nCaseid, nSectionid, bundles, nUPid, nUDid]);
    } catch (error) {
        res = { success: false, error };
    }
    const row = res?.success && Array.isArray(res.data) ? res.data[0] : undefined;
    if (!row) {
        logger.error(`upload route access look-up failed: ${res?.error?.message ?? res?.error ?? 'no row'}`);
        throw checkFailed();
    }

    // Every id named must be found, and all of them in the same single case.
    const found: unknown[] = [];
    if (nCaseid !== null) found.push(row.nCaseCase);
    if (nSectionid !== null) found.push(row.nSectionCase);
    if (bundles.length) {
        const cases = Array.isArray(row.aBundleCases) ? row.aBundleCases : [];
        if (cases.length !== bundles.length) found.push(null);
        found.push(...cases);
    }
    if (nUPid !== null) found.push(row.nUploadCase);
    if (nUDid !== null) found.push(row.nUploadRowCase);
    const aCases: unknown[] = Array.isArray(row.aCases) ? row.aCases : [];
    if (found.some((c) => typeof c !== 'string' || !c) || aCases.length !== 1 || typeof aCases[0] !== 'string') throw refused();
    const theCase = (aCases[0] as string).toLowerCase();
    if (found.some((c) => (c as string).toLowerCase() !== theCase)) throw refused();

    const bAdmin = row.bAdmin === true;
    if (!bAdmin && row.bMember !== true) throw refused();
    return { nCaseid: theCase, bAdmin };
}
