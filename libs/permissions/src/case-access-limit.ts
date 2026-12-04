/**
 * Per-case access limit, the pure part: which cases a request names (directly or through a child id), and the SQL
 * texts the server gate runs. No database, clock or Nest wiring here; the gate lives with the hosts.
 */
import { isUuidText } from '@app/api-kernel';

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

/** Every case reference in a query or body object. Only own, top-level keys; only UUID text; duplicates removed. */
export function collectCaseRefs(source: unknown): readonly CaseRef[] {
  if (source === null || typeof source !== 'object' || Array.isArray(source)) return [];
  const out: CaseRef[] = [];
  const seen = new Set<string>();
  const add = (kind: CaseRefKind, value: unknown): void => {
    if (!isUuidText(value)) return;
    const id = value.toLowerCase();
    const key = `${kind}:${id}`;
    if (seen.has(key)) return;
    seen.add(key);
    out.push({ kind, id });
  };
  for (const [key, kind] of Object.entries(CASE_REF_KEYS)) {
    if (!Object.prototype.hasOwnProperty.call(source, key)) continue;
    const value = (source as Record<string, unknown>)[key];
    if (key === 'jCaseids') {
      if (Array.isArray(value)) for (const item of value) add(kind, item);
    } else {
      add(kind, value);
    }
  }
  return out;
}

/** $1 = id. One row { nCaseid } or none. One constant per non-'case' kind. */
export const CASE_OF_REF_SQL: Readonly<Record<Exclude<CaseRefKind, 'case'>, string>> = Object.freeze({
  bundleDetail: `SELECT s."nCaseid" AS "nCaseid" FROM "BundleDetail" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundledetailid" = $1::uuid LIMIT 1`,
  bundle: `SELECT s."nCaseid" AS "nCaseid" FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundleid" = $1::uuid LIMIT 1`,
  section: `SELECT s."nCaseid" AS "nCaseid" FROM "SectionMaster" s WHERE s."nSectionid" = $1::uuid LIMIT 1`,
  session: `SELECT "nCaseid" AS "nCaseid" FROM "RSessionMaster" WHERE "nSesid" = $1::uuid AND "dDelDt" IS NULL LIMIT 1`,
  fact: `SELECT "nCaseid" AS "nCaseid" FROM "FactMaster" WHERE "nFSid" = $1::uuid LIMIT 1`,
  task: `SELECT "nCaseid" AS "nCaseid" FROM "TaskMaster" WHERE "nTaskid" = $1::uuid LIMIT 1`,
  export: `SELECT "nCaseid" AS "nCaseid" FROM "ExportMaster" WHERE "nExportid" = $1::uuid LIMIT 1`,
  present: `SELECT "nCaseid" AS "nCaseid" FROM present."PresentationMaster" WHERE "nPresentid" = $1::uuid LIMIT 1`,
  upload: `SELECT "nCaseid" AS "nCaseid" FROM "UploadMaster" WHERE "nUPid" = $1::uuid LIMIT 1`,
});

/** $1 = nUserid, $2 = nCaseid. One row { bMember, bEnded }: a TeamRelation row in the case, and the limit has passed. */
export const CASE_ACCESS_STATE_SQL =
  `SELECT EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nUserid" = $1::uuid AND tr."nCaseid" = $2::uuid) AS "bMember", ` +
  `public.et_case_access_ended($1::uuid, $2::uuid) AS "bEnded"`;

export const CASE_ACCESS_ENDED_CODE = 'case_access_ended';
export const CASE_ACCESS_ENDED_MESSAGE = 'Your access to this case has ended.';
export const CASE_ACCESS_CHECK_UNAVAILABLE_CODE = 'check_unavailable';
