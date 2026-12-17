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
 *
 * Task 21 narrows one kind to a Case Admin action (owner 2026-12-05: stopping a shared pagination job):
 * CASE_OBJECTS_CASE_ADMIN_SQL adds bCaseAdmin, an active TeamRelation row of the object's case carrying the Case Admin
 * role (CASE_ADMIN_ROLE_ID, case-admin.ts), and the verdict's requireCaseAdmin reads it.
 */
import { isUuidText } from '@app/api-kernel';
import { CASE_ADMIN_ROLE_ID } from './case-admin';

/** A row of a CASE_OBJECTS_ACCESS query: one per id asked ($2), whether or not the object exists. */
export interface CaseObjectAccessRow {
  /** The id asked, as text. */
  readonly nRefid?: string | null;
  /** The object's case; null when the object does not exist or carries no case. */
  readonly nCaseid?: string | null;
  readonly bAdmin?: boolean | null;
  readonly bMember?: boolean | null;
  readonly bEnded?: boolean | null;
  /** CASE_OBJECTS_CASE_ADMIN_SQL only: an active TeamRelation row of the object's case with the Case Admin role. */
  readonly bCaseAdmin?: boolean | null;
}

/**
 * $1 = the caller (uuid), $2 = the object ids (uuid[]). `caseOf` is a sub-select over `i.id` (the id being asked)
 * that answers at most one "nCaseid". Every id gets one row (LEFT JOIN): an unknown id answers nCaseid NULL.
 * `caseAdmin` adds "bCaseAdmin": the caller's active (cStatus 'A') TeamRelation row of that case holds the Case
 * Admin role (the role id comes from the one constant, never typed here; CaseAdminMiddleware's notion, plus the
 * active-row test).
 */
function caseObjectsAccessSql(caseOf: string, caseAdmin = false): string {
  const caseAdminColumn = caseAdmin
    ? `
  (t."nCaseid" IS NOT NULL AND EXISTS (SELECT 1 FROM "TeamRelation" tr
     WHERE tr."nCaseid" = t."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A' AND tr."nRoleid" = '${CASE_ADMIN_ROLE_ID}'::uuid)) AS "bCaseAdmin",`
    : '';
  return `SELECT i.id::text AS "nRefid", t."nCaseid"::text AS "nCaseid",
  EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true) AS "bAdmin",
  (t."nCaseid" IS NOT NULL AND EXISTS (SELECT 1 FROM "TeamRelation" tr
     WHERE tr."nCaseid" = t."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')) AS "bMember",${caseAdminColumn}
  (t."nCaseid" IS NOT NULL AND public.et_case_access_ended($1::uuid, t."nCaseid")) AS "bEnded"
 FROM unnest($2::uuid[]) AS i(id)
 LEFT JOIN LATERAL (${caseOf}) t ON true`;
}

/** Where a pagination job's case is stored (Paginationtask.nPtaskid → nCaseid). */
const PAGINATION_TASK_CASE = `SELECT p."nCaseid" FROM "Paginationtask" p WHERE p."nPtaskid" = i.id LIMIT 1`;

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
  paginationTask: caseObjectsAccessSql(PAGINATION_TASK_CASE),
  /** A presentation schedule row (present.PMContact.nPCid). */
  presentSchedule: caseObjectsAccessSql(`SELECT p."nCaseid" FROM present."PMContact" p WHERE p."nPCid" = i.id LIMIT 1`),
  /** An issue (RIssueMaster.nIid): its own nCaseid, else its claim's (IssueCategory.nCaseid). */
  issue: caseObjectsAccessSql(`SELECT COALESCE(im."nCaseid", ic."nCaseid") AS "nCaseid" FROM "RIssueMaster" im
     LEFT JOIN "IssueCategory" ic ON ic."nICid" = im."nICid" WHERE im."nIid" = i.id LIMIT 1`),
  /** A claim (IssueCategory.nICid). */
  claim: caseObjectsAccessSql(`SELECT ic."nCaseid" FROM "IssueCategory" ic WHERE ic."nICid" = i.id LIMIT 1`),
  // Task 20: the kinds the read routes name (tabinfo, file_metadata, getfiledata, sharedusers, getweblinklist,
  // getbatchlogdetail).
  /** A document (BundleDetail.nBundledetailid): its section's case, else its bundle's section's (CASE_OF_REF_SQL.bundleDetail). */
  document: caseObjectsAccessSql(`SELECT s."nCaseid" FROM "BundleDetail" b LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."nBundleid"
     JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(b."nSectionid", bm."nSectionid") WHERE b."nBundledetailid" = i.id LIMIT 1`),
  /** A folder (BundleMaster.nBundleid): its section's case (CASE_OF_REF_SQL.bundle). */
  folder: caseObjectsAccessSql(`SELECT s."nCaseid" FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundleid" = i.id LIMIT 1`),
  /** A DocLink (DocMaster.nDocid). */
  docLink: caseObjectsAccessSql(`SELECT d."nCaseid" FROM "DocMaster" d WHERE d."nDocid" = i.id LIMIT 1`),
  /** A fact (FactMaster.nFSid). */
  fact: caseObjectsAccessSql(`SELECT f."nCaseid" FROM "FactMaster" f WHERE f."nFSid" = i.id LIMIT 1`),
  /** A web link (WebMaster.nWebid). */
  webLink: caseObjectsAccessSql(`SELECT w."nCaseid" FROM "WebMaster" w WHERE w."nWebid" = i.id LIMIT 1`),
  /** A batch-file log (Batchlog.nBlogid). */
  batchLog: caseObjectsAccessSql(`SELECT b."nCaseid" FROM "Batchlog" b WHERE b."nBlogid" = i.id LIMIT 1`),
  // Task 26: the C1 writes that name these objects by their own id (the quick-mark deletes, DELETE bundles/saved-search).
  /** A quick mark (RHighlights.nHid). */
  quickMark: caseObjectsAccessSql(`SELECT h."nCaseid" FROM "RHighlights" h WHERE h."nHid" = i.id LIMIT 1`),
  /** A saved search (SavedSearch.nSearchid; nCaseid NOT NULL, assets/sql-migrations/2026-06-04_savedsearch.up.sql). */
  savedSearch: caseObjectsAccessSql(`SELECT ss."nCaseid" FROM "SavedSearch" ss WHERE ss."nSearchid" = i.id LIMIT 1`),
  // Security finding V7 (permission audit 2026-12-08): the builders that edit / delete these by their own id alone.
  /** A contact company (ContactCompany.nCompanyid): public.et_companybuilder. */
  company: caseObjectsAccessSql(`SELECT cc."nCaseid" FROM "ContactCompany" cc WHERE cc."nCompanyid" = i.id LIMIT 1`),
  /** A contact role / occupation (ContactRole.nCRoleid): public.et_contact_rolebuilder, et_contact_case_rolebuilder. */
  contactRole: caseObjectsAccessSql(`SELECT cr."nCaseid" FROM "ContactRole" cr WHERE cr."nCRoleid" = i.id LIMIT 1`),
  /** A tag (TagMaster.nTagid): public.et_tag_builder. */
  tag: caseObjectsAccessSql(`SELECT tm."nCaseid" FROM "TagMaster" tm WHERE tm."nTagid" = i.id LIMIT 1`),
});

export type CaseObjectKind = keyof typeof CASE_OBJECTS_ACCESS_SQL;

/**
 * Task 21: the kinds whose change is a Case Admin / platform admin action, each resolving its case exactly as in
 * CASE_OBJECTS_ACCESS_SQL and adding "bCaseAdmin". Read with caseObjectsVerdict(..., { requireCaseAdmin: true }).
 */
export const CASE_OBJECTS_CASE_ADMIN_SQL = Object.freeze({
  /** Stop a pagination job: shared by the whole case (owner 2026-12-05: Case Admin or platform admin only). */
  paginationTask: caseObjectsAccessSql(PAGINATION_TASK_CASE, true),
});

export type CaseAdminObjectKind = keyof typeof CASE_OBJECTS_CASE_ADMIN_SQL;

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

/** Longest id list one read may name: export / tab lists can name a whole bundle's documents (Task 20). */
export const CASE_OBJECTS_MAX_READ_IDS = 5000;

/** The canonical (8-4-4-4-12) object ids of `values`, lower-cased and de-duplicated, or null when one is not. */
function readIds(values: readonly unknown[]): string[] | null {
  if (values.length > CASE_OBJECTS_MAX_READ_IDS * 4) return null;
  if (!values.every(isObjectId)) return null;
  const ids = [...new Set((values as string[]).map((id) => id.toLowerCase()))];
  return ids.length > CASE_OBJECTS_MAX_READ_IDS ? null : ids;
}

/**
 * The object ids of a JSON-text list input, the way the SPs behind tabinfo, file_metadata and getweblinklist read it
 * (`parameter ->> 'x'` as jsonb): a JSON array of id strings, or (allowScalar, tabinfo: jsonb `"x" @> "x"`) one JSON
 * string. Lower-cased and de-duplicated; [] for an empty array. null (the request is malformed: 400, nothing looked
 * up) for text that is not JSON, any other shape, an element that is not an object id, or more than
 * CASE_OBJECTS_MAX_READ_IDS ids.
 */
export function jsonIdList(value: unknown, allowScalar = false): string[] | null {
  if (typeof value !== 'string') return null;
  let parsed: unknown;
  try {
    parsed = JSON.parse(value);
  } catch {
    return null;
  }
  if (typeof parsed === 'string') return allowScalar ? readIds([parsed]) : null;
  return Array.isArray(parsed) ? readIds(parsed) : null;
}

/**
 * The object ids of a Postgres array literal (`{a,b}`, what `::uuid[]` reads), as export/getfiledata's jFolders / jFiles
 * carry them. Absent, '' (the SP's NULLIF) and `{}` name none ([]); an element may be double-quoted and padded with
 * spaces. null (malformed: 400) for anything else: no braces, a nested array, NULL, an empty element, an element that
 * is not an object id, or more than CASE_OBJECTS_MAX_READ_IDS ids.
 */
export function pgArrayIdList(value: unknown): string[] | null {
  if (value === undefined || value === null || value === '') return [];
  if (typeof value !== 'string') return null;
  const text = value.trim();
  if (!text.startsWith('{') || !text.endsWith('}')) return null;
  const inner = text.slice(1, -1).trim();
  if (!inner) return [];
  const items = inner.split(',').map((item) => {
    const bare = item.trim();
    return bare.length >= 2 && bare.startsWith('"') && bare.endsWith('"') ? bare.slice(1, -1) : bare;
  });
  return readIds(items);
}

export interface CaseObjectsCaller {
  /** The platform-admin answer to use; when omitted, the row's bAdmin (UserMaster.isAdmin) is read. */
  readonly isAdmin?: boolean;
  /** An edge token's case list: every object's case must be in it, admins included. 'membership' or absent: no ceiling. */
  readonly caseScope?: 'membership' | readonly string[];
  /** Refuse an ended member here (realtime-server), or leave it to the host's access-limit helper (JWT apps). */
  readonly refuseEnded: boolean;
  /**
   * Task 21: a non-admin must hold the Case Admin role on an active row of the object's case (the row's bCaseAdmin,
   * which only CASE_OBJECTS_CASE_ADMIN_SQL answers); an ordinary member is refused.
   */
  readonly requireCaseAdmin?: boolean;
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
    if (caller.requireCaseAdmin && row.bCaseAdmin !== true) return refused;
    if (caller.refuseEnded && row.bEnded !== false) return refused;
  }
  return { allowed: true, isAdmin: admin, cases: [...cases] };
}
