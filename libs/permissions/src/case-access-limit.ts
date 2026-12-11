/**
 * Per-case access limit, the pure part: which cases a request names (directly or through a child id), and the SQL
 * texts the server gate runs, and the route allow-list marker (a SetMetadata). No database, clock or other Nest wiring
 * here; the gate lives with the hosts.
 */
import { SetMetadata } from '@nestjs/common';

export type CaseRefKind =
  | 'case' | 'bundleDetail' | 'bundle' | 'section' | 'session' | 'fact' | 'task' | 'export' | 'present' | 'upload';

export interface CaseRef { kind: CaseRefKind; id: string }

/** Request key -> kind. The order of the keys is the order of the refs collectCaseRefs returns. */
export const CASE_REF_KEYS: Readonly<Record<string, CaseRefKind>> = Object.freeze({
  nCaseid: 'case',
  jCaseids: 'case',
  nBundledetailid: 'bundleDetail',
  nBundleid: 'bundle',
  nSectionid: 'section',
  nSesid: 'session',
  nSessionid: 'session',
  nFSid: 'fact',
  nFactid: 'fact',
  nTaskid: 'task',
  nExportid: 'export',
  nPresentid: 'present',
  nUPid: 'upload',
});

/** Longest array read per key. A longer one is not cut: it is reported as overflow and the gate refuses the request. */
export const CASE_REF_MAX_ELEMENTS = 500;

/**
 * The lower-case 8-4-4-4-12 form of a value Postgres' ::uuid would read as one: surrounding whitespace, one pair of
 * braces and hyphens are dropped, then exactly 32 hex digits must remain. Anything else is null (no ref).
 */
function canonicalUuid(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  let text = value.trim();
  if (text.startsWith('{') && text.endsWith('}')) text = text.slice(1, -1);
  text = text.replace(/-/g, '');
  if (!/^[0-9a-f]{32}$/i.test(text)) return null;
  text = text.toLowerCase();
  return `${text.slice(0, 8)}-${text.slice(8, 12)}-${text.slice(12, 16)}-${text.slice(16, 20)}-${text.slice(20)}`;
}

/** The candidate values of one key: an array's elements, JSON text read as an array (case keys), or the value itself. */
function candidates(key: string, kind: CaseRefKind, value: unknown): { items: readonly unknown[]; overflow: boolean } {
  let v = value;
  if (typeof v === 'string' && (key === 'jCaseids' || kind === 'case') && v.trim().startsWith('[')) {
    try { v = JSON.parse(v); } catch { return { items: [], overflow: false }; }
  }
  if (!Array.isArray(v)) return { items: [v], overflow: false };
  return { items: v.slice(0, CASE_REF_MAX_ELEMENTS), overflow: v.length > CASE_REF_MAX_ELEMENTS };
}

/** What a query or body names. `overflow` is true when any key held an array longer than CASE_REF_MAX_ELEMENTS. */
export interface CaseRefScan { refs: readonly CaseRef[]; overflow: boolean }

/** Every case reference in a query or body object, and whether any key's array was too long to read in full. */
export function scanCaseRefs(source: unknown): CaseRefScan {
  const out: CaseRef[] = [];
  let overflow = false;
  if (source === null || typeof source !== 'object' || Array.isArray(source)) return { refs: out, overflow };
  const seen = new Set<string>();
  for (const [key, kind] of Object.entries(CASE_REF_KEYS)) {
    if (!Object.prototype.hasOwnProperty.call(source, key)) continue;
    const found = candidates(key, kind, (source as Record<string, unknown>)[key]);
    if (found.overflow) overflow = true;
    for (const item of found.items) {
      const id = canonicalUuid(item);
      if (id === null) continue;
      const dedupe = `${kind}:${id}`;
      if (seen.has(dedupe)) continue;
      seen.add(dedupe);
      out.push({ kind, id });
    }
  }
  return { refs: out, overflow };
}

/** Every case reference in a query or body object (UUID text in any form Postgres accepts; duplicates removed). Callers that must fail closed use scanCaseRefs. */
export function collectCaseRefs(source: unknown): readonly CaseRef[] {
  return scanCaseRefs(source).refs;
}

/** $1 = id. One row { nCaseid } or none. One constant per non-'case' kind. */
export const CASE_OF_REF_SQL: Readonly<Record<Exclude<CaseRefKind, 'case'>, string>> = Object.freeze({
  bundleDetail: `SELECT s."nCaseid" AS "nCaseid" FROM "BundleDetail" b LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."nBundleid" JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(b."nSectionid", bm."nSectionid") WHERE b."nBundledetailid" = $1::uuid LIMIT 1`,
  bundle: `SELECT s."nCaseid" AS "nCaseid" FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundleid" = $1::uuid LIMIT 1`,
  section: `SELECT s."nCaseid" AS "nCaseid" FROM "SectionMaster" s WHERE s."nSectionid" = $1::uuid LIMIT 1`,
  session: `SELECT "nCaseid" AS "nCaseid" FROM "RSessionMaster" WHERE "nSesid" = $1::uuid AND "dDelDt" IS NULL LIMIT 1`,
  fact: `SELECT "nCaseid" AS "nCaseid" FROM "FactMaster" WHERE "nFSid" = $1::uuid LIMIT 1`,
  task: `SELECT "nCaseid" AS "nCaseid" FROM "TaskMaster" WHERE "nTaskid" = $1::uuid LIMIT 1`,
  export: `SELECT "nCaseid" AS "nCaseid" FROM "ExportMaster" WHERE "nExportid" = $1::uuid LIMIT 1`,
  present: `SELECT "nCaseid" AS "nCaseid" FROM present."PresentationMaster" WHERE "nPresentid" = $1::uuid LIMIT 1`,
  upload: `SELECT "nCaseid" AS "nCaseid" FROM "UploadMaster" WHERE "nUPid" = $1::uuid LIMIT 1`,
});

/**
 * $1 = uuid[] of ids of one kind. One row per element of $1, in its order (WITH ORDINALITY): { nRefid, nCaseid }, where
 * nCaseid is what that kind's CASE_OF_REF_SQL answers for the element, run unchanged as a LATERAL subquery (same joins,
 * same LIMIT 1), and null when it has no row. One query per kind instead of one per id.
 */
export const CASE_OF_REFS_SQL: Readonly<Record<Exclude<CaseRefKind, 'case'>, string>> = Object.freeze(
  Object.fromEntries(Object.entries(CASE_OF_REF_SQL).map(([kind, one]) => [kind,
    'SELECT ids.id::text AS "nRefid", hit."nCaseid" AS "nCaseid" FROM unnest($1::uuid[]) WITH ORDINALITY AS ids(id, ord) ' +
    `LEFT JOIN LATERAL (${one.replace('$1::uuid', 'ids.id')}) hit ON true ORDER BY ids.ord`,
  ])) as Record<Exclude<CaseRefKind, 'case'>, string>,
);

/**
 * $1 = nUserid, $2 = uuid[] of case ids. One row per element of $2, in its order (WITH ORDINALITY):
 * { nCaseid, bMember, bEnded, bRevoked }. One query for every case a request names.
 *  - bMember: the person has an ACTIVE TeamRelation row in the case (cStatus 'A'). Task 30 R1 (owner 2026-12-06,
 *    "Yes, block all"): a row with any other status counts as no membership anywhere case access is decided.
 *  - bEnded: their limit there has passed (et_case_access_ended); read only while CASE_ACCESS_ENFORCE is on.
 *  - bRevoked: they have rows in the case but none is active. Such a person was made inactive and is refused every
 *    case-scoped request, whatever the switch says. Task 30 fix round 1 (C1, controller ruling 2026-12-06): a session
 *    assignment does not change this answer. An inactive row is treated exactly like no row ("inactive = removed"),
 *    so what an assignment allows a person with no row is granted to them too, and only where it is granted to a
 *    person with no row: the routes marked @CaseAccessAssignmentRoute and the own-work helpers (the route's own rule),
 *    and (Task 31) the routes marked @CaseAccessSessionRoute: 'session' = the assigned session only, 'case' = the
 *    route's own rows (B2). Never every route of the case.
 */
export const CASE_ACCESS_STATE_BATCH_SQL =
  'SELECT ids.id::text AS "nCaseid", ' +
  'EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nUserid" = $1::uuid AND tr."nCaseid" = ids.id AND tr."cStatus" = \'A\') AS "bMember", ' +
  'public.et_case_access_ended($1::uuid, ids.id) AS "bEnded", ' +
  '(EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nUserid" = $1::uuid AND tr."nCaseid" = ids.id) ' +
  'AND NOT EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nUserid" = $1::uuid AND tr."nCaseid" = ids.id AND tr."cStatus" = \'A\')) AS "bRevoked" ' +
  'FROM unnest($2::uuid[]) WITH ORDINALITY AS ids(id, ord) ORDER BY ids.ord';

/**
 * Task 30 fix round 1 (I1): CASE_ACCESS_STATE_BATCH_SQL for the switch OFF, membership only. The same columns and the
 * same membership and revoked tests, with `bEnded` the constant false, so public.et_case_access_ended is never called
 * while the limit waits for the switch. The switch is a limit switch, not a kill switch for membership: an inactive
 * row is refused either way (owner: "membership revocation applies regardless"). Pinned to the text above.
 */
export const CASE_ACCESS_MEMBERSHIP_BATCH_SQL = CASE_ACCESS_STATE_BATCH_SQL.replace(
  'public.et_case_access_ended($1::uuid, ids.id) AS "bEnded"', 'false AS "bEnded"');

/**
 * Task 30 fix round 1 (C1, controller ruling 2026-12-06): the explicit allow-list of routes where a session assignment
 * alone is a legitimate way in, so a person whose team rows in the case are all inactive gets there exactly what a
 * person with no row gets (the route's own rule decides): the live session read through the session gate
 * (SESSION_ACCESS_SQL and its list forms) and the own-object helpers (the B1 own-work exception). The case-access
 * interceptor lets a `revoked` verdict through to such a handler only; every other route under the gate refuses it.
 * The reason is required and is what the Task 30 report lists per route.
 */
export const CASE_ACCESS_ASSIGNMENT_ROUTE = 'etabella:case-access-assignment-route';

export function CaseAccessAssignmentRoute(reason: string): MethodDecorator {
  if (typeof reason !== 'string' || !reason.trim()) throw new Error('CaseAccessAssignmentRoute needs a reason');
  return SetMetadata(CASE_ACCESS_ASSIGNMENT_ROUTE, reason.trim());
}

/** The allow-list reason a route handler carries, or null when it is not on the list. */
export function caseAccessAssignmentRouteOf(handler: unknown): string | null {
  if (typeof handler !== 'function') return null;
  const reason = Reflect.getMetadata(CASE_ACCESS_ASSIGNMENT_ROUTE, handler);
  return typeof reason === 'string' && reason ? reason : null;
}

export const CASE_ACCESS_ENDED_CODE = 'case_access_ended';
export const CASE_ACCESS_ENDED_MESSAGE = 'Your access to this case has ended.';
export const CASE_ACCESS_CHECK_UNAVAILABLE_CODE = 'check_unavailable';
/** Task 30 R1: the refusal of a person whose team rows in the case are all inactive (the socket servers' "revoked"). */
export const CASE_ACCESS_REVOKED_CODE = 'case_access_revoked';
export const CASE_ACCESS_REVOKED_MESSAGE = 'You do not have access to this case.';

/**
 * Task 31 (review C2, owner 2026-12-06 "fix before go-live"; controller rulings Q2 / Q3): a person with NO active team
 * row in a case (no row at all, or only inactive rows) is refused every case-scoped request by the HTTP gate
 * (verdict `no_access`), except on
 *  - the routes of the assignment allow-list (@CaseAccessAssignmentRoute): the route's own rule decides; and
 *  - the routes marked @CaseAccessSessionRoute, where an assignment to a realtime session lets the person through:
 *      'session' (B1 + SESSION_ACCESS_SQL): every session the request names in that case is one the person is assigned
 *                to (RSessionDetail."dDelDt" IS NULL, session not deleted); a request that names no session there is
 *                refused. Every other child ref of that case in the request (document, bundle, section, task,
 *                export, upload, presentation) is refused too; a fact ref passes only when the person owns it
 *                (CASE_ACCESS_FACT_OWNED_SQL; Task 31 fix round 1, I1). For the live-session reads.
 *      'case'    (B2 own work): the person is assigned to a session of that case that is not deleted (the assignment
 *                clause of CASES_LIST_AUDIENCE_SQL). For the routes that only return or change the caller's own rows.
 * With the access limit on (CASE_ACCESS_ENFORCE) an assignment whose case access has ended does not count.
 */
export type CaseAccessSessionScope = 'session' | 'case';
export const CASE_ACCESS_SESSION_ROUTE = 'etabella:case-access-session-route';

export interface CaseAccessSessionRouteMeta { scope: CaseAccessSessionScope; reason: string }

export function CaseAccessSessionRoute(scope: CaseAccessSessionScope, reason: string): MethodDecorator {
  if (scope !== 'session' && scope !== 'case') throw new Error('CaseAccessSessionRoute needs a scope: session or case');
  if (typeof reason !== 'string' || !reason.trim()) throw new Error('CaseAccessSessionRoute needs a reason');
  return SetMetadata(CASE_ACCESS_SESSION_ROUTE, Object.freeze({ scope, reason: reason.trim() }));
}

/** The session-route marker a route handler carries, or null when it has none. */
export function caseAccessSessionRouteOf(handler: unknown): CaseAccessSessionRouteMeta | null {
  if (typeof handler !== 'function') return null;
  const meta = Reflect.getMetadata(CASE_ACCESS_SESSION_ROUTE, handler);
  return meta && (meta.scope === 'session' || meta.scope === 'case') && typeof meta.reason === 'string' ? meta : null;
}

/**
 * $1 = nUserid, $2 = uuid[] of session ids. One row per element of $2, in its order: { nSesid, nCaseid, bAssigned,
 * bEnded }. nCaseid is null when the session does not exist or is deleted. bAssigned: an undeleted RSessionDetail row
 * of the person in that session (SESSION_ACCESS_SQL's assignment branch). bEnded: et_case_access_ended for the
 * session's case (the limit-on text; CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL has false there).
 */
export const CASE_ACCESS_SESSION_ASSIGNED_SQL =
  'SELECT ids.id::text AS "nSesid", r."nCaseid"::text AS "nCaseid", ' +
  'COALESCE(EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE), false) AS "bAssigned", ' +
  'COALESCE(public.et_case_access_ended($1::uuid, r."nCaseid"), false) AS "bEnded" ' +
  'FROM unnest($2::uuid[]) WITH ORDINALITY AS ids(id, ord) ' +
  'LEFT JOIN "RSessionMaster" r ON r."nSesid" = ids.id AND r."dDelDt" IS NULL ORDER BY ids.ord';

/** CASE_ACCESS_SESSION_ASSIGNED_SQL with the switch off: bEnded is the constant false (no et_case_access_ended call). */
export const CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL = CASE_ACCESS_SESSION_ASSIGNED_SQL.replace(
  'COALESCE(public.et_case_access_ended($1::uuid, r."nCaseid"), false) AS "bEnded"', 'false AS "bEnded"');

/**
 * $1 = nUserid, $2 = uuid[] of case ids. One row per element of $2, in its order: { nCaseid, bAssigned, bEnded }.
 * bAssigned: the person is assigned (RSessionDetail not deleted) to a session of the case that is not deleted, the
 * assignment clause of CASES_LIST_AUDIENCE_SQL. bEnded as above.
 */
export const CASE_ACCESS_CASE_ASSIGNED_SQL =
  'SELECT ids.id::text AS "nCaseid", ' +
  'EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid" ' +
  'WHERE r."nCaseid" = ids.id AND r."dDelDt" IS NULL AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE) AS "bAssigned", ' +
  'public.et_case_access_ended($1::uuid, ids.id) AS "bEnded" ' +
  'FROM unnest($2::uuid[]) WITH ORDINALITY AS ids(id, ord) ORDER BY ids.ord';

/**
 * Task 31 fix round 1 (review I1): $1 = nUserid, $2 = uuid[] of fact ids. One row per element of $2, in its order:
 * { nFSid, bOwned }. bOwned: the fact exists and the person is its owner (FactMaster."nUserid", the owner test of
 * FACT_OWNER_SESSION_ASSIGNED_SQL, the B1 own-work rule). Under the 'session' scope a fact ref of a case where the
 * person has no active row passes only when they own it.
 */
export const CASE_ACCESS_FACT_OWNED_SQL =
  'SELECT ids.id::text AS "nFSid", COALESCE(f."nUserid" = $1::uuid, false) AS "bOwned" ' +
  'FROM unnest($2::uuid[]) WITH ORDINALITY AS ids(id, ord) ' +
  'LEFT JOIN "FactMaster" f ON f."nFSid" = ids.id ORDER BY ids.ord';

/**
 * Task 31 fix round 1 (review I2): $1 = nUserid, $2 = uuid[] of task ids. One row per element of $2, in its order:
 * { nTaskid, bOwned }. bOwned: the task exists and the person created it (TaskMaster."nUserid"). Under the 'case'
 * scope a task shared with a person who has no active row (TaskShared) is not theirs.
 */
export const CASE_ACCESS_TASK_OWNED_SQL =
  'SELECT ids.id::text AS "nTaskid", COALESCE(t."nUserid" = $1::uuid, false) AS "bOwned" ' +
  'FROM unnest($2::uuid[]) WITH ORDINALITY AS ids(id, ord) ' +
  'LEFT JOIN "TaskMaster" t ON t."nTaskid" = ids.id ORDER BY ids.ord';

/** CASE_ACCESS_CASE_ASSIGNED_SQL with the switch off. */
export const CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL = CASE_ACCESS_CASE_ASSIGNED_SQL.replace(
  'public.et_case_access_ended($1::uuid, ids.id) AS "bEnded"', 'false AS "bEnded"');
