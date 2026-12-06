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
 *    assignment does not change this answer. An inactive row is treated exactly like no row, so what an assignment
 *    allows a person with no row (the live session through the session gate, the own-work exception) is granted only
 *    on the routes marked @CaseAccessAssignmentRoute and inside the own-work helpers, never case-wide.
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
