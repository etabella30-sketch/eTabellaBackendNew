/**
 * Who may change (delete, overwrite, re-order) an object of a case that a request names only by its own id: the
 * routes of Task 19 (contact, upload row, pagination job, presentation schedule, issue, claim, a case itself). The
 * stored procedures behind them act on the id whatever case it is in, so the host resolves the object's case on the
 * server and checks the caller against it before any write. Pure: SQL texts and the yes / no over their rows; the
 * hosts run the query and answer in their own error shape.
 *
 * The rule is the minimum the case-access-limit plan sets where no guarded write route for the object kind exists:
 * a platform admin (UserMaster.isAdmin), or an active member of the object's case (TeamRelation cStatus 'A'): the
 * membership test of FACT_CREATE_TARGET_SQL (fact-create.ts) and of coreapi's task / section create gates.
 * `bEnded` is the access limit's ended test (public.et_case_access_ended). It answers false when there is no
 * TeamRelation row or the case is NULL, so it is never read as a membership test: a non-admin needs a resolved case
 * AND bMember AND NOT bEnded. Whether bEnded is read is the host's choice (`refuseEnded`): realtime-server refuses an
 * ended member always (CASE_MEMBER_SQL); the JWT apps leave it to assertCaseAccessLimit and its release switch.
 */
import { isUuidText } from '@app/api-kernel';

/** A row of a CASE_OBJECTS_ACCESS query: one per id asked ($2), whether or not the object exists. */
export interface CaseObjectAccessRow {
  /** The id asked, as text. */
  readonly nRefid?: string | null;
  /** The object's case; null when the object does not exist or carries no case. */
  readonly nCaseid?: string | null;
  readonly bAdmin?: boolean | null;
  readonly bMember?: boolean | null;
  readonly bEnded?: boolean | null;
}

/**
 * $1 = the caller (uuid), $2 = the object ids (uuid[]). `caseOf` is a sub-select over `i.id` (the id being asked)
 * that answers at most one "nCaseid". Every id gets one row (LEFT JOIN): an unknown id answers nCaseid NULL.
 */
function caseObjectsAccessSql(caseOf: string): string {
  return `SELECT i.id::text AS "nRefid", t."nCaseid"::text AS "nCaseid",
  EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true) AS "bAdmin",
  (t."nCaseid" IS NOT NULL AND EXISTS (SELECT 1 FROM "TeamRelation" tr
     WHERE tr."nCaseid" = t."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')) AS "bMember",
  (t."nCaseid" IS NOT NULL AND public.et_case_access_ended($1::uuid, t."nCaseid")) AS "bEnded"
 FROM unnest($2::uuid[]) AS i(id)
 LEFT JOIN LATERAL (${caseOf}) t ON true`;
}

/** The kinds of object Task 19's routes name, each with the one place its case is stored. */
export const CASE_OBJECTS_ACCESS_SQL = Object.freeze({
  /** A case named directly (issue/deletedemoissuedetail's nCaseid): it must exist. */
  case: caseObjectsAccessSql(`SELECT c."nCaseid" FROM "CaseMaster" c WHERE c."nCaseid" = i.id LIMIT 1`),
  /** public.et_contactbuilder deletes / edits by nContactid alone. */
  contact: caseObjectsAccessSql(`SELECT c."nCaseid" FROM "ContactMaster" c WHERE c."nContactid" = i.id LIMIT 1`),
  /** An upload row (UploadDetail.nUDid), through its upload job (UploadMaster.nCaseid). */
  uploadRow: caseObjectsAccessSql(`SELECT um."nCaseid" FROM "UploadDetail" ud JOIN "UploadMaster" um ON um."nUPid" = ud."nUPid"
     WHERE ud."nUDid" = i.id LIMIT 1`),
  /** A pagination job (Paginationtask.nPtaskid). */
  paginationTask: caseObjectsAccessSql(`SELECT p."nCaseid" FROM "Paginationtask" p WHERE p."nPtaskid" = i.id LIMIT 1`),
  /** A presentation schedule row (present.PMContact.nPCid). */
  presentSchedule: caseObjectsAccessSql(`SELECT p."nCaseid" FROM present."PMContact" p WHERE p."nPCid" = i.id LIMIT 1`),
  /** An issue (RIssueMaster.nIid): its own nCaseid, else its claim's (IssueCategory.nCaseid). */
  issue: caseObjectsAccessSql(`SELECT COALESCE(im."nCaseid", ic."nCaseid") AS "nCaseid" FROM "RIssueMaster" im
     LEFT JOIN "IssueCategory" ic ON ic."nICid" = im."nICid" WHERE im."nIid" = i.id LIMIT 1`),
  /** A claim (IssueCategory.nICid). */
  claim: caseObjectsAccessSql(`SELECT ic."nCaseid" FROM "IssueCategory" ic WHERE ic."nICid" = i.id LIMIT 1`),
});

export type CaseObjectKind = keyof typeof CASE_OBJECTS_ACCESS_SQL;

/** Longest id list one request may name (the delete / sequence lists are one screen's issues or claims). */
export const CASE_OBJECTS_MAX_IDS = 500;

const NIL_UUID = '00000000-0000-0000-0000-000000000000';

/** An object id a write may name: a UUID other than the nil one (several SPs read nil as "every row"). */
export function isObjectId(value: unknown): value is string {
  return isUuidText(value) && value !== NIL_UUID;
}

/**
 * The ids of a list input, lower-cased and de-duplicated, or null when the list is not an array of 1 to
 * CASE_OBJECTS_MAX_IDS object ids (the request is malformed: 400, nothing looked up).
 */
export function objectIdList(value: unknown): string[] | null {
  if (!Array.isArray(value) || value.length === 0 || value.length > CASE_OBJECTS_MAX_IDS) return null;
  if (!value.every(isObjectId)) return null;
  return [...new Set(value.map((id: string) => id.toLowerCase()))];
}

export interface CaseObjectsCaller {
  /** The platform-admin answer to use; when omitted, the row's bAdmin (UserMaster.isAdmin) is read. */
  readonly isAdmin?: boolean;
  /** An edge token's case list: every object's case must be in it, admins included. 'membership' or absent: no ceiling. */
  readonly caseScope?: 'membership' | readonly string[];
  /** Refuse an ended member here (realtime-server), or leave it to the host's access-limit helper (JWT apps). */
  readonly refuseEnded: boolean;
}

/** The verdict over a CASE_OBJECTS_ACCESS query's rows. `cases`: the distinct resolved cases (lower case). */
export interface CaseObjectsVerdict {
  readonly allowed: boolean;
  readonly isAdmin: boolean;
  readonly cases: readonly string[];
}

/**
 * Whether the caller may change every object in `ids`: one refused id refuses them all. A missing row, an object
 * with no case (non-admins), a caseScope miss, no active membership, or (refuseEnded) an ended member refuses.
 */
export function caseObjectsVerdict(rows: readonly CaseObjectAccessRow[] | null | undefined, ids: readonly string[], caller: CaseObjectsCaller): CaseObjectsVerdict {
  const list = Array.isArray(rows) ? rows : [];
  const byId = new Map<string, CaseObjectAccessRow>();
  for (const row of list) if (typeof row?.nRefid === 'string') byId.set(row.nRefid.toLowerCase(), row);
  const admin = typeof caller.isAdmin === 'boolean' ? caller.isAdmin : list.length > 0 && list.every((row) => row?.bAdmin === true);
  const scope = Array.isArray(caller.caseScope) ? new Set(caller.caseScope.map((id) => String(id).toLowerCase())) : null;
  const cases = new Set<string>();
  const refused: CaseObjectsVerdict = { allowed: false, isAdmin: admin, cases: [] };
  if (!ids.length) return refused;
  for (const id of ids) {
    const row = byId.get(id.toLowerCase());
    if (!row) return refused;
    const nCaseid = isUuidText(row.nCaseid) ? row.nCaseid.toLowerCase() : null;
    if (scope && (!nCaseid || !scope.has(nCaseid))) return refused;
    if (nCaseid) cases.add(nCaseid);
    if (admin) continue;
    if (!nCaseid || row.bMember !== true) return refused;
    if (caller.refuseEnded && row.bEnded !== false) return refused;
  }
  return { allowed: true, isAdmin: admin, cases: [...cases] };
}
