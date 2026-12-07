import * as path from 'path';
import { Logger } from '@nestjs/common';

const logger = new Logger('CaseFileAccess');

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** `doc/case<uuid>/<at least one more segment>`, on the path relative to ASSETS after resolving. */
const CASE_FILE_RE = /^doc\/case([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\/[^/]/;

/**
 * Case rule for a file key ($1 caller, $2 uuid case or null, $3 legacy integer case or null): an
 * active global admin (UserMaster.isAdmin, cStatus 'A'), or an ACTIVE TeamRelation member (cStatus 'A', Task 30 R1) of
 * the case the key names whose own account is active (UserMaster.cStatus 'A'). A disabled account gets nothing. Shared with
 * the download app (apps/download/src/auth/download-access.ts re-exports it) so both use one rule.
 * "bAllowed" is the access answer (batchfile and coreapi read only this). "bAdmin" and "aCases" (the
 * member cases the key matched) feed the download app's Export / Download (ED) check, which runs
 * after the access limit.
 */
export const KEY_CASE_ACCESS_SQL = `
WITH m AS (
    SELECT DISTINCT c."nCaseid"::text AS "nCaseid"
    FROM "CaseMaster" c
    JOIN "TeamRelation" tr ON tr."nCaseid" = c."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'
    JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A'
    WHERE c."nCaseid" = $2::uuid OR c."ZnCaseid" = $3::int
), a AS (
    SELECT EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."isAdmin" = true AND u."cStatus" = 'A' AND u."nUserid" = $1::uuid) AS b
)
SELECT ((SELECT a.b FROM a) OR EXISTS (SELECT 1 FROM m)) AS "bAllowed",
       (SELECT a.b FROM a) AS "bAdmin",
       ARRAY(SELECT m."nCaseid" FROM m) AS "aCases"
`;

/**
 * The case (lower-case uuid) an already-contained absolute path under `baseDir` belongs to, or null
 * when it is not inside `doc/case<uuid>/`. Judged on where the path lands (callers pass the output
 * of resolveInside), so `doc/case<A>/../case<B>/x` belongs to B.
 */
export function caseOfAssetPath(baseDir: unknown, resolvedPath: unknown): string | null {
    if (typeof baseDir !== 'string' || !baseDir || typeof resolvedPath !== 'string' || !resolvedPath) return null;
    const rel = path.relative(path.resolve(baseDir), resolvedPath);
    if (!rel || rel === '..' || rel.startsWith('..' + path.sep) || path.isAbsolute(rel)) return null;
    const m = CASE_FILE_RE.exec(rel.split(path.sep).join('/'));
    return m ? m[1].toLowerCase() : null;
}

export type CaseFileAccess = { ok: true; nCaseid: string } | { ok: false; status: 403 | 500 };

/**
 * Read/write gate for a case file under ASSETS: 403 unless the path is in `doc/case<uuid>/` and the
 * caller (token nMasterid) is a member of that case or a global admin; 500 when the lookup failed.
 * Callers answer with a generic message and must not touch the file unless ok.
 */
export async function caseFileAccess(
    db: { rowQuery(text: string, params?: any[]): Promise<any> },
    nMasterid: unknown,
    baseDir: unknown,
    resolvedPath: unknown,
): Promise<CaseFileAccess> {
    const nCaseid = caseOfAssetPath(baseDir, resolvedPath);
    if (!nCaseid || typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)) return { ok: false, status: 403 };
    let res: any;
    try {
        res = await db.rowQuery(KEY_CASE_ACCESS_SQL, [nMasterid, nCaseid, null]);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success) {
        logger.error(`case file access lookup failed: ${res?.error?.message ?? res?.error}`);
        return { ok: false, status: 500 };
    }
    return res.data?.[0]?.bAllowed === true ? { ok: true, nCaseid } : { ok: false, status: 403 };
}

/** The case a bucket key names: a uuid (`doc/case<uuid>/`) or a legacy integer (`doc/case<ZnCaseid>/`), never both. */
export interface CaseObjectKey {
    nCaseid: string | null;
    nZnCaseid: number | null;
}

/**
 * The case a bucket object key names, or null. Keys are never resolved on disk, so the key itself must already be
 * normal: `doc/case<uuid>/<segment>[/<segment>...]` or `doc/case<integer>/...` (a legacy CaseMaster.ZnCaseid: 1 to
 * 999999999, no sign, no leading zero), no leading '/', and no segment that is empty, '.' or '..', or holds a
 * backslash or a control character (so `doc/case<A>/../case<B>/x` is refused, not re-read as B). A segment is also
 * judged once percent-decoded, so an encoded '.', '..', '/' or '\' (`%2e%2e`, `%2f`, `%5c`) is refused too. The
 * upload app's caseOfObjectKey (get-file-url) is the uuid-only form of this rule without the decoded check.
 */
export function caseOfObjectKey(key: unknown): CaseObjectKey | null {
    if (typeof key !== 'string' || key.length > 1024) return null;
    const match = /^doc\/case([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[1-9][0-9]{0,8})\/(.+)$/.exec(key);
    if (!match) return null;
    // eslint-disable-next-line no-control-regex
    const unsafe = (s: string) => !s || s === '.' || s === '..' || /[\\/\u0000-\u001f\u007f]/.test(s);
    const decoded = (s: string) => {
        try {
            return decodeURIComponent(s);
        } catch {
            return s; // a bare '%' that is no escape: the text as it is
        }
    };
    if (match[2].split('/').some((segment) => unsafe(segment) || unsafe(decoded(segment)))) return null;
    return UUID_RE.test(match[1])
        ? { nCaseid: match[1].toLowerCase(), nZnCaseid: null }
        : { nCaseid: null, nZnCaseid: Number(match[1]) };
}

/**
 * $1 legacy integer case (CaseMaster.ZnCaseid): the case uuid(s) it names, at most two (enough to tell "exactly one"
 * from "none" and "more than one"; ZnCaseid has no unique constraint we can rely on). Read only.
 */
export const LEGACY_CASE_SQL = `
SELECT ARRAY(SELECT c."nCaseid"::text FROM "CaseMaster" c WHERE c."ZnCaseid" = $1::int ORDER BY 1 LIMIT 2) AS "aCases"
`;

export type CaseObjectKeyAccess =
    | { ok: true; nCaseid: string; scope: { bAdmin: boolean; nCaseids: string[] } }
    | { ok: false; status: 400 | 403 | 500 };

async function firstRow(db: { rowQuery(text: string, params?: any[]): Promise<any> }, sql: string, params: unknown[], what: string): Promise<{ row: any } | null> {
    let res: any;
    try {
        res = await db.rowQuery(sql, params);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success) {
        logger.error(`case object key ${what} lookup failed: ${res?.error?.message ?? res?.error}`);
        return null;
    }
    return { row: res.data?.[0] };
}

/**
 * Read gate for a bucket object key, before any read or write of the bucket: 400 when the key is not a case key
 * (caseOfObjectKey). A legacy integer key is first resolved to its one case uuid (LEGACY_CASE_SQL); an integer that
 * names no case or more than one is refused 403, as an unknown case is. Then, for the uuid: 403 unless the caller
 * (token nMasterid) is an active member of that case or an active global admin (KEY_CASE_ACCESS_SQL). 500 when a
 * lookup failed. On success `nCaseid` is the (resolved) case, also for an admin on no team, and `scope` is the
 * ModuleScope the Export / Download check takes (bAdmin from the same SQL, nCaseids = the member cases).
 */
export async function caseObjectKeyAccess(
    db: { rowQuery(text: string, params?: any[]): Promise<any> },
    nMasterid: unknown,
    key: unknown,
): Promise<CaseObjectKeyAccess> {
    const parsed = caseOfObjectKey(key);
    if (!parsed) return { ok: false, status: 400 };
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)) return { ok: false, status: 403 };
    let nCaseid = parsed.nCaseid;
    if (nCaseid === null) {
        const legacy = await firstRow(db, LEGACY_CASE_SQL, [parsed.nZnCaseid], 'legacy case');
        if (!legacy) return { ok: false, status: 500 };
        const cases = Array.isArray(legacy.row?.aCases) ? legacy.row.aCases.filter((c: unknown) => typeof c === 'string' && UUID_RE.test(c)) : [];
        if (cases.length !== 1) return { ok: false, status: 403 };
        nCaseid = (cases[0] as string).toLowerCase();
    }
    const access = await firstRow(db, KEY_CASE_ACCESS_SQL, [nMasterid, nCaseid, null], 'access');
    if (!access) return { ok: false, status: 500 };
    const row = access.row;
    if (row?.bAllowed !== true) return { ok: false, status: 403 };
    const nCaseids = Array.isArray(row.aCases) ? row.aCases.filter((c: unknown): c is string => typeof c === 'string') : [];
    return { ok: true, nCaseid, scope: { bAdmin: row.bAdmin === true, nCaseids } };
}
