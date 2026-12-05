import { ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCaseAccessLimit, CaseAccessGateService, caseAccessException, isCaseAccessEnforced, lookupIsAdmin } from '@app/global/case-access';
import { assertModuleAllowed, assertModuleAllowedInSomeCase } from '@app/global/utility/module-permission/module-permission';
import { ModulePermissionReader } from '@app/permissions';

const logger = new Logger('DownloadAccess');

type RowDb = Pick<DbService, 'rowQuery'>;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * The only object layout GET /download serves: a case document, `doc/case<id>/<file>`, where <id> is
 * the case's nCaseid (uuid) or its legacy integer ZnCaseid. Every BundleDetail.cPath has this shape
 * (dev: 75,714 uuid keys and 228,829 integer keys, no other shapes). Exactly three segments; the
 * file name may hold spaces and punctuation (real names do) but no slash, backslash or control
 * character, and may not be `.` or `..`.
 */
const DOCUMENT_KEY_RE = /^doc\/case([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[1-9][0-9]{0,8})\/([^/\\\u0000-\u001f\u007f]{1,512})$/;

export interface DocumentKey {
    /** Case named by a uuid key, else null. */
    nCaseid: string | null;
    /** Case named by a legacy integer key (CaseMaster.ZnCaseid), else null. */
    nZnCaseid: number | null;
}

/** The case a Spaces key belongs to, or null when the key is not a case document. */
export function parseDocumentKey(key: unknown): DocumentKey | null {
    if (typeof key !== 'string') return null;
    const m = DOCUMENT_KEY_RE.exec(key);
    if (!m || m[2] === '.' || m[2] === '..') return null;
    return UUID_RE.test(m[1])
        ? { nCaseid: m[1].toLowerCase(), nZnCaseid: null }
        : { nCaseid: null, nZnCaseid: Number(m[1]) };
}

/**
 * Case rule for a key ($1 caller, $2 uuid case or null, $3 legacy integer case or null): a global
 * admin, or a TeamRelation member of the case the key names. Same membership rule as coreapi
 * FACT_CREATE_ACCESS_SQL and et_share_sectionbundle. "aCases": the case(s) the key names that the
 * caller is a member of (empty when only the admin rule allows), for the Export / Download check.
 */
export const KEY_CASE_ACCESS_SQL = `
WITH m AS (
    SELECT DISTINCT c."nCaseid"::text AS "nCaseid"
    FROM "CaseMaster" c
    JOIN "TeamRelation" tr ON tr."nCaseid" = c."nCaseid" AND tr."nUserid" = $1::uuid
    WHERE c."nCaseid" = $2::uuid OR c."ZnCaseid" = $3::int
)
SELECT (
    EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."isAdmin" = true AND u."nUserid" = $1::uuid)
    OR EXISTS (SELECT 1 FROM m)
) AS "bAllowed",
ARRAY(SELECT m."nCaseid" FROM m) AS "aCases"
`;

/**
 * Second chance for a key the case rule refused ($1 caller, $2 key): a document of a case the caller
 * is a member of stores exactly this key. Covers documents whose file sits under another case's
 * folder (dev: 10 documents of case 1131 point at doc/case1154/..., a case that does not exist).
 * Runs only after a refusal, since BundleDetail.cPath has no index.
 */
export const KEY_DOCUMENT_ACCESS_SQL = `
SELECT cardinality(x."aCases") > 0 AS "bAllowed", x."aCases"
FROM (
    SELECT ARRAY(
        SELECT DISTINCT s."nCaseid"::text
        FROM "BundleDetail" bd
        JOIN "SectionMaster" s ON s."nSectionid" = bd."nSectionid"
        JOIN "TeamRelation" tr ON tr."nCaseid" = s."nCaseid" AND tr."nUserid" = $1::uuid
        WHERE bd."cPath" = $2
    ) AS "aCases"
) x
`;

/**
 * Case rule for the selection routes ($1 caller, $2 nCaseid, $3 nSectionid or null): the case
 * exists, the section (when named) belongs to it, and the caller is a global admin or a TeamRelation
 * member of it. The selection SPs pick files by section, so the section check stops a member of
 * one case naming a section of another.
 */
export const CASE_ACCESS_SQL = `
SELECT (
    EXISTS (SELECT 1 FROM "CaseMaster" c WHERE c."nCaseid" = $2::uuid)
    AND ($3::uuid IS NULL OR EXISTS (
        SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = $3::uuid AND s."nCaseid" = $2::uuid
    ))
    AND (
        EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true)
        OR EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = $2::uuid AND tr."nUserid" = $1::uuid)
    )
) AS "bAllowed"
`;

/**
 * Documents named in a selection's jFiles that are not in the case it names ($1 nCaseid, $2 the
 * named ids): true when there are none. hyperlink/downloadfile needs it: with no nSectionid,
 * et_download_with_linkfiles picks jFiles by id alone, from any case. A document's case is its
 * section's, or with no section its bundle's section's; a document with neither is in no case, so
 * it is refused too.
 */
export const FILES_IN_CASE_SQL = `
SELECT NOT EXISTS (
    SELECT 1
    FROM "BundleDetail" bd
    LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
    LEFT JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")
    WHERE bd."nBundledetailid" = ANY($2::uuid[])
      AND s."nCaseid" IS DISTINCT FROM $1::uuid
) AS "bAllowed"
`;

const fileRefused = () => new ForbiddenException({ msg: -1, value: 'You are not permitted to download this file' });
const caseRefused = () => new ForbiddenException({ msg: -1, value: 'You are not permitted to download from this case' });
const lookupFailed = () => new InternalServerErrorException({ msg: -1, value: 'Could not check access to this download' });

async function allowed(db: RowDb, sql: string, params: unknown[], what: string): Promise<boolean> {
    return (await lookup(db, sql, params, what))?.bAllowed === true;
}

/** First row of an access lookup; throws the 500 when the lookup failed. */
async function lookup(db: RowDb, sql: string, params: unknown[], what: string): Promise<any> {
    let res: any;
    try {
        res = await db.rowQuery(sql, params);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success) {
        logger.error(`${what} access lookup failed: ${res?.error?.message ?? res?.error}`);
        throw lookupFailed();
    }
    return res.data?.[0];
}

/** The text case ids of a lookup row's "aCases" (absent or malformed = none). */
function casesOf(row: any): string[] {
    return Array.isArray(row?.aCases) ? row.aCases.filter((c: unknown): c is string => typeof c === 'string') : [];
}

/**
 * Read gate for GET /download?cPath: 403 unless the key is a case document (see parseDocumentKey)
 * and the caller ($nMasterid, the token user) may read that case; 500 when the lookup failed.
 * Nothing is fetched from Spaces before it passes.
 *
 * With `ed` (the Export / Download permission reader), a caller who may read the key is also refused
 * (403, the ED sentence) when ED is blocked in every case of theirs that grants it: first the case the
 * key names, then (only if that is refused) the cases whose documents store the key. 503 when the
 * permission cannot be read. A non-member keeps today's refusal; a global admin is never limited.
 */
export async function assertCanReadObject(db: RowDb, nMasterid: string, cPath: unknown, ed?: ModulePermissionReader): Promise<void> {
    const key = parseDocumentKey(cPath);
    if (!key || typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)) throw fileRefused();
    const byCase = await lookup(db, KEY_CASE_ACCESS_SQL, [nMasterid, key.nCaseid, key.nZnCaseid], 'file');
    let edRefusal: unknown = null;
    if (byCase?.bAllowed === true) {
        if (!ed) return;
        try {
            await assertModuleAllowedInSomeCase(ed, nMasterid, casesOf(byCase), 'ED');
            return;
        } catch (error) {
            if (!(error instanceof ForbiddenException)) throw error;
            edRefusal = error; // another case of the caller may still grant the key with ED allowed
        }
    }
    const byDocument = await lookup(db, KEY_DOCUMENT_ACCESS_SQL, [nMasterid, cPath], 'file');
    if (byDocument?.bAllowed === true) {
        if (ed) await assertModuleAllowedInSomeCase(ed, nMasterid, casesOf(byDocument), 'ED');
        return;
    }
    throw edRefusal ?? fileRefused();
}

/**
 * Gate for the selection routes (downloadfile, hyperlink/downloadfile, approximate/size,
 * downloadPresentReport): 403 unless CASE_ACCESS_SQL allows (nMasterid, nCaseid, nSectionid); 500
 * when the lookup failed. A missing case is refused: the selection SPs would otherwise still pick
 * files by section alone. With `ed`, then 403 (the ED sentence) when Export / Download is denied to
 * the caller in the case and switched on, 503 when that cannot be read.
 */
export async function assertCaseAccess(db: RowDb, nMasterid: string, nCaseid: unknown, nSectionid?: unknown, ed?: ModulePermissionReader): Promise<void> {
    const section = nSectionid === undefined || nSectionid === null || nSectionid === '' ? null : nSectionid;
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)
        || typeof nCaseid !== 'string' || !UUID_RE.test(nCaseid)
        || (section !== null && (typeof section !== 'string' || !UUID_RE.test(section)))) {
        throw caseRefused();
    }
    if (!(await allowed(db, CASE_ACCESS_SQL, [nMasterid, nCaseid, section], 'case'))) throw caseRefused();
    // Export / Download (ED): after membership, so a non-member keeps the answer above.
    if (ed) await assertModuleAllowed(ed, nMasterid, nCaseid, 'ED');
}

/**
 * The document ids a selection's jFiles names, read the way the selection SPs read it: a JSON array
 * whose top-level uuid strings they match (`jFiles @> to_jsonb("nBundledetailid")`). [] when it
 * names none; null when it is not a JSON array, which the SPs cannot read either.
 */
export function selectionDocumentIds(jFiles: unknown): string[] | null {
    if (jFiles === undefined || jFiles === null || jFiles === '') return [];
    if (typeof jFiles !== 'string') return null;
    let parsed: unknown;
    try {
        parsed = JSON.parse(jFiles);
    } catch {
        return null;
    }
    if (parsed === null) return [];
    if (!Array.isArray(parsed)) return null;
    const ids = parsed.filter((v): v is string => typeof v === 'string' && UUID_RE.test(v)).map((v) => v.toLowerCase());
    return [...new Set(ids)];
}

/**
 * Gate for hyperlink/downloadfile, after assertCaseAccess: 403 unless every document jFiles names is
 * in nCaseid (FILES_IN_CASE_SQL), or jFiles is not a JSON array; 500 when the lookup failed.
 */
export async function assertFilesInCase(db: RowDb, nCaseid: unknown, jFiles: unknown): Promise<void> {
    const ids = selectionDocumentIds(jFiles);
    if (ids === null || typeof nCaseid !== 'string' || !UUID_RE.test(nCaseid)) throw caseRefused();
    if (!ids.length) return;
    if (!(await allowed(db, FILES_IN_CASE_SQL, [nCaseid, ids], 'files'))) throw caseRefused();
}

/**
 * The nCaseid inside downloadPresentReport's `params` (base64 of a JSON object), decoded the same
 * way PresentReportService does (atob, then JSON.parse); null when it cannot be read.
 */
export function presentReportCase(params: unknown): string | null {
    if (typeof params !== 'string') return null;
    try {
        const parsed = JSON.parse(atob(params));
        return parsed && typeof parsed === 'object' && typeof parsed.nCaseid === 'string' ? parsed.nCaseid : null;
    } catch {
        return null;
    }
}

/**
 * The cases a document key names, for the access limit ($1 caller, $2 uuid case or null, $3 legacy integer case or
 * null), each with whether the caller is a team member of it.
 */
export const KEY_OWN_CASES_SQL = `
SELECT c."nCaseid"::text AS "nCaseid",
       EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = c."nCaseid" AND tr."nUserid" = $1::uuid) AS "bMember"
FROM "CaseMaster" c
WHERE c."nCaseid" = $2::uuid OR c."ZnCaseid" = $3::int
`;

/**
 * The cases the caller is a team member of that hold a document stored under exactly this key ($1 caller, $2 key):
 * the case rule's second chance (a document can sit under another case's folder). BundleDetail.cPath has no index, so
 * this scans it: it runs only for a caller who is not a member of the case the key names.
 */
export const KEY_DOCUMENT_CASES_SQL = `
SELECT s."nCaseid"::text AS "nCaseid"
FROM "BundleDetail" bd
LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")
JOIN "TeamRelation" tr ON tr."nCaseid" = s."nCaseid" AND tr."nUserid" = $1::uuid
WHERE bd."cPath" = $2
`;

/** Rows of a look-up for the access limit; 503 (the interceptor's body) when it failed. */
export async function limitRowsOf(db: RowDb, sql: string, params: unknown[]): Promise<any[]> {
    let res: any;
    try {
        res = await db.rowQuery(sql, params);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success || !Array.isArray(res.data)) {
        logger.error(`case look-up for the access limit failed: ${res?.error?.message ?? res?.error ?? 'the query returned no result'}`);
        throw caseAccessException({ kind: 'unavailable' });
    }
    return res.data;
}

/** nCaseid of each row of a look-up for the access limit. */
export async function caseIdsOf(db: RowDb, sql: string, params: unknown[]): Promise<string[]> {
    const rows = await limitRowsOf(db, sql, params);
    return rows.map((row: any) => row?.nCaseid).filter((id: unknown): id is string => typeof id === 'string');
}

/**
 * Per-case access limit for the selection routes, after assertCaseAccess: refuses a caller whose access to
 * `nCaseid` has ended (403, same body as the interceptor), 503 when the check fails. Inert unless CASE_ACCESS_ENFORCE.
 * `isAdmin` is the middleware's answer (CallerIsAdmin); undefined makes the helper look it up.
 */
export async function assertCaseWithinLimit(gate: Pick<CaseAccessGateService, 'check'>, db: RowDb, nMasterid: unknown, nCaseid: unknown, isAdmin?: boolean): Promise<void> {
    await assertCaseAccessLimit(gate, db, nMasterid, [{ nCaseid }], undefined, isAdmin);
}

/**
 * Per-case access limit for GET /download?cPath, after assertCanReadObject. Order: switch, admin (nothing else is
 * looked up for an admin), the key's own case (uuid, or the legacy integer looked up); only a caller who is not a
 * member of that case also has the cases of documents stored under this key checked (the second chance). A key that
 * is not a case document names no case here (the existing gate refuses it).
 */
export async function assertKeyWithinLimit(gate: Pick<CaseAccessGateService, 'check'>, db: RowDb, nMasterid: unknown, cPath: unknown, isAdmin?: boolean): Promise<void> {
    if (!isCaseAccessEnforced()) return;
    const key = parseDocumentKey(cPath);
    if (!key || typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)) return;
    if (isAdmin === true || (isAdmin === undefined && await lookupIsAdmin(db, nMasterid))) return;
    const own = await limitRowsOf(db, KEY_OWN_CASES_SQL, [nMasterid, key.nCaseid, key.nZnCaseid]);
    const ids = own.map((row: any) => row?.nCaseid).filter((id: unknown): id is string => typeof id === 'string');
    if (!own.some((row: any) => row?.bMember === true)) ids.push(...await caseIdsOf(db, KEY_DOCUMENT_CASES_SQL, [nMasterid, cPath]));
    if (ids.length) await assertCaseAccessLimit(gate, db, nMasterid, [...new Set(ids)].map((nCaseid) => ({ nCaseid })), undefined, false);
}
