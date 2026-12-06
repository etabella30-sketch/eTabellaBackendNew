import * as path from 'path';
import { Logger } from '@nestjs/common';

const logger = new Logger('CaseFileAccess');

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** `doc/case<uuid>/<at least one more segment>`, on the path relative to ASSETS after resolving. */
const CASE_FILE_RE = /^doc\/case([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\/[^/]/;

/**
 * Case rule for a file key ($1 caller, $2 uuid case or null, $3 legacy integer case or null): a
 * global admin (UserMaster.isAdmin), or an ACTIVE TeamRelation member (cStatus 'A', Task 30 R1) of the case the key names. Shared with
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
    WHERE c."nCaseid" = $2::uuid OR c."ZnCaseid" = $3::int
), a AS (
    SELECT EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."isAdmin" = true AND u."nUserid" = $1::uuid) AS b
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
