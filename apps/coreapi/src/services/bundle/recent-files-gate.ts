import { ForbiddenException } from '@nestjs/common';
import { caseAccessException, isCaseAccessEnforced } from '@app/global/case-access/case-access.interceptor';

/*
 * Task 31 fix round 2 (re-review out of scope 2): recent files leaked document names.
 *  - et_insert_recent_file stores any nBDid; et_recent_files with cType P / N lists the caller's rows across every case
 *    and returns the file name, tab and exhibit number. The gate never saw nBDid.
 *  - insert/recent: nBDid must be a document of the named case; a non-admin must also be an active member of that case
 *    (switch on: not ended), or already own a RecentFiles row for it. 403 before the SP otherwise; 503 if the look-up fails.
 *  - recentFile: a non-admin gets only documents of cases where they hold an active row (switch on: not ended), for
 *    every cType; so a session assignee with no team row gets no document names. Fail closed.
 */
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const isUuid = (v: unknown): v is string => typeof v === 'string' && UUID_RE.test(v);

/** Task 31 fix round 3 (M5): a document's case through its section, else its bundle's (as DOCUMENT_SESSION_ASSIGNED_SQL). */
const DOC_SECTION = `"BundleDetail" bd LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
  JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")`;

const DOC_CASE = `SELECT s."nCaseid" FROM ${DOC_SECTION} WHERE bd."nBundledetailid" = $1::uuid`;

/** $1 nBDid, $2 nCaseid, $3 caller. */
export const RECENT_INSERT_TARGET_SQL = `SELECT
  EXISTS (${DOC_CASE} AND s."nCaseid" = $2::uuid) AS "bDocInCase",
  EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $2::uuid AND t."nUserid" = $3::uuid AND t."cStatus" = 'A') AS "bMember",
  EXISTS (SELECT 1 FROM "RecentFiles" r WHERE r."nBDid" = $1::uuid AND r."nUserid" = $3::uuid) AS "bOwnRow"`;
/** RECENT_INSERT_TARGET_SQL with the access limit (asked while CASE_ACCESS_ENFORCE is on). */
export const RECENT_INSERT_TARGET_LIMIT_SQL = RECENT_INSERT_TARGET_SQL.replace(
  `t."cStatus" = 'A') AS "bMember"`,
  `t."cStatus" = 'A' AND NOT public.et_case_access_ended($3::uuid, $2::uuid)) AS "bMember"`,
);

/** $1 document ids, $2 caller: the ids whose case the caller holds an active row in. */
export const RECENT_DOCS_ACCESSIBLE_SQL = `SELECT bd."nBundledetailid" FROM ${DOC_SECTION}
 WHERE bd."nBundledetailid" = ANY($1::uuid[])
   AND EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = s."nCaseid" AND t."nUserid" = $2::uuid AND t."cStatus" = 'A')`;
/** RECENT_DOCS_ACCESSIBLE_SQL with the access limit. */
export const RECENT_DOCS_ACCESSIBLE_LIMIT_SQL = RECENT_DOCS_ACCESSIBLE_SQL.replace(
  `t."cStatus" = 'A')`,
  `t."cStatus" = 'A' AND NOT public.et_case_access_ended($2::uuid, s."nCaseid"))`,
);

export interface RecentDb {
  rowQuery(text: string, params: unknown[]): Promise<any>;
}

const refused = () => new ForbiddenException('You do not have access to this document.');

export async function assertCanInsertRecent(
  db: RecentDb,
  body: { nBDid?: unknown; nCaseid?: unknown; nMasterid?: unknown } | null | undefined,
  isAdmin: boolean,
  enforced: () => boolean = isCaseAccessEnforced,
): Promise<void> {
  const { nBDid, nCaseid, nMasterid } = body ?? {};
  if (!isUuid(nBDid) || !isUuid(nCaseid) || !isUuid(nMasterid)) throw refused();
  let row: any;
  try {
    const res = await db.rowQuery(enforced() ? RECENT_INSERT_TARGET_LIMIT_SQL : RECENT_INSERT_TARGET_SQL, [nBDid, nCaseid, nMasterid]);
    row = res?.success && Array.isArray(res.data) ? res.data[0] : undefined;
  } catch {
    row = undefined;
  }
  if (!row || typeof row.bDocInCase !== 'boolean') throw caseAccessException({ kind: 'unavailable' })!;
  if (row.bDocInCase !== true) throw refused();
  if (isAdmin) return;
  if (row.bMember !== true && row.bOwnRow !== true) throw refused();
}

export async function filterRecentFiles<T>(
  db: RecentDb,
  rows: T,
  caller: unknown,
  isAdmin: boolean,
  enforced: () => boolean = isCaseAccessEnforced,
): Promise<T> {
  if (!Array.isArray(rows)) return rows;
  if (isAdmin) return rows;
  if (!rows.length) return rows;
  if (!isUuid(caller)) return [] as unknown as T;
  const ids = [...new Set(rows.map((r: any) => String(r?.nBundledetailid ?? '').toLowerCase()).filter(isUuid))];
  if (!ids.length) return [] as unknown as T;
  let keep: Set<string>;
  try {
    const res = await db.rowQuery(enforced() ? RECENT_DOCS_ACCESSIBLE_LIMIT_SQL : RECENT_DOCS_ACCESSIBLE_SQL, [ids, caller]);
    if (!res?.success || !Array.isArray(res.data)) return [] as unknown as T;
    keep = new Set(res.data.map((r: any) => String(r?.nBundledetailid).toLowerCase()));
  } catch {
    return [] as unknown as T;
  }
  return rows.filter((r: any) => keep.has(String(r?.nBundledetailid ?? '').toLowerCase())) as unknown as T;
}
