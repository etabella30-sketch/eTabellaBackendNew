import { DbService } from '@app/global/db/pg/db.service';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';

/**
 * Roles and access card (plan 2026-12-11-roles-and-access-card, owner R2): what a case admin may never give. Shared by
 * the permission routes (access-card.middleware), assignteam (people-card.middleware) and userbuilder (team-setup service).
 *  - R2 (a): the Case Admin role, or a role based on it (et_role_base), is a super admin's alone;
 *  - R2 (b): a case admin turns on only keys they hold themselves (et_my_case_catalogue).
 * Every check that cannot be read refuses (CHECK_FAILED).
 */
export const CASE_ADMIN_ROLE_REFUSAL = {
  message: 'Only a super admin can give the Case Admin role or change it.',
  cCode: 'case_admin_role',
} as const;

/** R2 (b): the keys a change would turn on that the case admin does not hold go in jKeys. */
export const NOT_HELD_MESSAGE = 'You can only give permissions you have yourself. A super admin can give the others.';

export const CHECK_FAILED = { message: 'Your permissions could not be checked. Try again.', cCode: 'permission_denied' } as const;

export type RoleGrantRefusal = { message: string; cCode: string; jKeys?: string[] };

/** $1 a role, $2 the Case Admin role: true when $1 is the Case Admin role or a role based on it. */
export const CASE_ADMIN_ROLE_SQL = `SELECT (lower($1::text) = lower($2::text) OR public.et_role_base($1::uuid) IS NOT DISTINCT FROM $2::uuid) AS "bCaseAdmin"`;

/**
 * The keys of $4 (text[]) a change turns on that the caller $2 does not hold in case $1: not on for role $3 in the case
 * before (no role: nothing was on) and not in et_my_case_catalogue of the caller.
 */
export const KEYS_GAINED_SQL = `WITH was AS (SELECT unnest(CASE WHEN $3::uuid IS NULL THEN '{}'::text[] ELSE public.et_case_role_on($1::uuid, $3::uuid) END) AS k), held AS (SELECT m."cKey" AS k FROM public.et_my_case_catalogue($1::uuid, $2::uuid) m) SELECT coalesce(array_agg(DISTINCT x ORDER BY x), '{}'::text[]) AS "aKeys" FROM unnest($4::text[]) x WHERE x NOT IN (SELECT k FROM was WHERE k IS NOT NULL) AND x NOT IN (SELECT k FROM held WHERE k IS NOT NULL)`;

/** The keys on for role $2 in case $1 (what someone given the role gets). */
export const ROLE_KEYS_SQL = `SELECT coalesce(public.et_case_role_on($1::uuid, $2::uuid), '{}'::text[]) AS "aKeys"`;

const sameId = (a: unknown, b: unknown) => String(a ?? '').trim().toLowerCase() === String(b ?? '').trim().toLowerCase();

async function firstRow(db: DbService, sql: string, params: unknown[]): Promise<any | null> {
  try {
    const res: any = await db.rowQuery(sql, params);
    return res?.success && Array.isArray(res.data) ? res.data[0] ?? null : null;
  } catch {
    return null;
  }
}

/** The text[] column aKeys of the first row; null when it cannot be read. */
export async function keyList(db: DbService, sql: string, params: unknown[]): Promise<string[] | null> {
  const row = await firstRow(db, sql, params);
  return row && Array.isArray(row.aKeys) ? row.aKeys.map(String) : null;
}

/** True when the role is the Case Admin role or based on it; null when it cannot be read (the caller refuses). */
export async function isCaseAdminRole(db: DbService, nRoleid: unknown): Promise<boolean | null> {
  if (typeof nRoleid !== 'string' || !nRoleid) return false;
  if (sameId(nRoleid, CASE_ADMIN_ROLE_ID)) return true;
  const row = await firstRow(db, CASE_ADMIN_ROLE_SQL, [nRoleid, CASE_ADMIN_ROLE_ID]);
  return row ? row.bCaseAdmin === true : null;
}

/** R2 (b): of `after`, the keys not on for `was` (a role, or none) that the caller lacks; null when it cannot be read. */
export async function keysGained(db: DbService, nCaseid: unknown, nUserid: unknown, was: unknown, after: readonly string[]): Promise<string[] | null> {
  if (!after.length) return [];
  const role = typeof was === 'string' && was ? was : null;
  return keyList(db, KEYS_GAINED_SQL, [nCaseid, nUserid, role, [...after]]);
}

/** The R2 (b) refusal for the keys gained (null = none gained); CHECK_FAILED when they could not be read. */
export function notHeldRefusal(gained: string[] | null): RoleGrantRefusal | null {
  if (gained === null) return { ...CHECK_FAILED };
  if (gained.length) return { message: NOT_HELD_MESSAGE, cCode: 'permission_not_held', jKeys: gained };
  return null;
}

/**
 * Why a case admin may not give role `nRoleid` in case `nCaseid` to someone whose role there was `was` (null = none):
 * the Case Admin role (R2 (a)) or a key of the role they do not hold (R2 (b)). null = they may.
 */
export async function roleGrantRefusal(db: DbService, nCaseid: unknown, caller: unknown, nRoleid: unknown, was: unknown): Promise<RoleGrantRefusal | null> {
  const ca = await isCaseAdminRole(db, nRoleid);
  if (ca === null) return { ...CHECK_FAILED };
  if (ca) return { ...CASE_ADMIN_ROLE_REFUSAL };
  const on = await keyList(db, ROLE_KEYS_SQL, [nCaseid, nRoleid]);
  return notHeldRefusal(on === null ? null : await keysGained(db, nCaseid, caller, was, on));
}
