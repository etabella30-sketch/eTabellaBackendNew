import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { VIEW_CASE } from '../case/case-card.middleware';
import { NOT_CASE_ADMIN, PEOPLE_DENIED, missingPeopleKey } from '../team/people-card.middleware';
import { caseOfTeam } from '../../services/team/team-case-scope';
import {
  CASE_ADMIN_ROLE_REFUSAL, CHECK_FAILED, isCaseAdminRole, keyList, keysGained, notHeldRefusal,
} from './role-grant-guard';

export {
  CASE_ADMIN_ROLE_REFUSAL, CASE_ADMIN_ROLE_SQL, KEYS_GAINED_SQL, NOT_HELD_MESSAGE, isCaseAdminRole, keysGained,
} from './role-grant-guard';

/**
 * Roles and access card (plan 2026-12-11-roles-and-access-card, owner R1-R4). For a case admin (a super admin passes
 * through, as before) every case role and permission route needs the active Case Admin role in the case (the
 * CaseAdminMiddleware before this one), View case and the function's key; and
 *  - R2 (a): never the Case Admin role, or a role based on it (et_role_base): not given, saved, reset, renamed, removed
 *    or copied by a case admin;
 *  - R2 (b): a case admin turns on only keys they hold themselves (et_my_case_catalogue);
 *  - R4 (a): the permissions of anyone in the case but a super admin, a case admin and themselves.
 */
export const ACCESS = {
  CREATE_ROLE: 'access.create_or_copy_role',
  RENAME_ROLE: 'access.rename_role',
  REMOVE_ROLE: 'access.remove_role',
  EDIT_ROLE: 'access.edit_role_permissions',
  RESET_ROLE: 'access.reset_role_to_default',
  CHANGE_ROLE: 'access.change_a_users_role',
  PERSON_PERMS: 'access.change_a_persons_permissions',
  RESET_PERSON: 'access.reset_a_person_to_role',
  TEAM_PERMS: 'access.change_a_teams_permissions',
} as const;

/** The refusal sentence of each key; the front end adds who can give access. */
export const ACCESS_DENIED: Record<string, string> = {
  [VIEW_CASE]: PEOPLE_DENIED[VIEW_CASE],
  [ACCESS.CREATE_ROLE]: 'You do not have permission to create or copy roles in this case.',
  [ACCESS.RENAME_ROLE]: 'You do not have permission to rename roles in this case.',
  [ACCESS.REMOVE_ROLE]: 'You do not have permission to remove roles in this case.',
  [ACCESS.EDIT_ROLE]: "You do not have permission to change roles' permissions in this case.",
  [ACCESS.RESET_ROLE]: 'You do not have permission to reset roles to their default in this case.',
  [ACCESS.CHANGE_ROLE]: "You do not have permission to change people's roles in this case.",
  [ACCESS.PERSON_PERMS]: "You do not have permission to change people's permissions in this case.",
  [ACCESS.RESET_PERSON]: 'You do not have permission to reset people to their role in this case.',
  [ACCESS.TEAM_PERMS]: "You do not have permission to change teams' permissions in this case.",
};

export type PersonLock = 'self' | 'super_admin' | 'case_admin' | 'not_member' | 'unknown';
/** R4 (a): whose permissions a case admin may not change, and why. */
export const PERSON_LOCKED: Record<PersonLock, string> = {
  self: 'You cannot change your own permissions. A super admin can.',
  super_admin: "Only a super admin can change a super admin's permissions.",
  case_admin: "Only a super admin can change a case admin's permissions.",
  not_member: 'You can only change the permissions of someone in this case.',
  unknown: 'This person could not be checked. Try again.',
};

/**
 * The keys role $1 can have after "Reset to default" (it follows the global role again): its global grants, and every
 * key of a legacy module (the reset puts the legacy modules back too; counting them all only refuses more).
 */
export const GLOBAL_ROLE_KEYS_SQL = `SELECT coalesce(array_agg(c."cKey" ORDER BY c."cKey"), '{}'::text[]) AS "aKeys" FROM "PermissionCatalogue" c LEFT JOIN "RoleCatalogueGrant" g ON g."nRoleid" = $1::uuid AND g."cKey" = c."cKey" WHERE c."nPMid" IS NOT NULL OR coalesce(g."bOn", false)`;

/** The catalogue keys of legacy module $1 (useroverride / teamoverride name a module, not a key). */
export const MODULE_KEYS_SQL = `SELECT coalesce(array_agg("cKey" ORDER BY "cKey"), '{}'::text[]) AS "aKeys" FROM "PermissionCatalogue" WHERE "nPMid" = $1::int`;

/**
 * What "Reset to role" can give person $2 back in case $1. A Reset clears the person's own changes and rebuilds their
 * "UserPermission" rows from the team verdict, else the role (et_perm_recompute without the person's change), so it
 * gives back: the keys of every module denied now and not denied after it (a direct denial with no change row too),
 * and the keys of the person's own Deny changes by key. Not every "UserPermission" row: those of the role stay
 * (e2e 2026-12-11: reading them all refused Reset for almost everyone).
 */
export const PERSON_DENIED_KEYS_SQL = `SELECT coalesce(array_agg(DISTINCT d.k ORDER BY d.k), '{}'::text[]) AS "aKeys" FROM (SELECT o."cKey" AS k FROM "UserCatalogueOverride" o WHERE o."nCaseid" = $1::uuid AND o."nUserid" = $2::uuid AND o."bActive" AND NOT o."bAllow" UNION SELECT c."cKey" FROM "PermissionCatalogue" c WHERE c."nPMid" IN (SELECT up."nPMid" FROM "UserPermission" up WHERE up."nCaseid" = $1::uuid AND up."nUserid" = $2::uuid AND NOT coalesce((SELECT NOT v."bAllow" FROM public.et_team_perm_verdict($1::uuid, $2::uuid) v WHERE v."nPMid" = up."nPMid"), EXISTS (SELECT 1 FROM public.et_user_role_denied($1::uuid, $2::uuid) d WHERE d."nPMid" = up."nPMid")))) d`;

/** Person $1 in case $2 ($3 the Case Admin role): super admin, their rows in the case, their Case Admin rows there. */
export const PERSON_TARGET_SQL = `SELECT coalesce(u."isAdmin", false) AS "isAdmin", (SELECT count(*) FROM "TeamRelation" t WHERE t."nCaseid" = $2::uuid AND t."nUserid" = u."nUserid")::int AS "nHere", (SELECT count(*) FROM "TeamRelation" t WHERE t."nCaseid" = $2::uuid AND t."nUserid" = u."nUserid" AND t."nRoleid" = $3::uuid)::int AS "nAdmin" FROM "UserMaster" u WHERE u."nUserid" = $1::uuid`;

const sameId = (a: unknown, b: unknown) => String(a ?? '').trim().toLowerCase() === String(b ?? '').trim().toLowerCase();
const bodyOf = (req: Request) => (req.body ?? {}) as Record<string, unknown>;
const queryOf = (req: Request) => (req.query ?? {}) as Record<string, unknown>;

async function firstRow(db: DbService, sql: string, params: unknown[]): Promise<any | null> {
  try {
    const res: any = await db.rowQuery(sql, params);
    return res?.success && Array.isArray(res.data) ? res.data[0] ?? null : null;
  } catch {
    return null;
  }
}

/** R4 (a): the lock on the person for the case admin, null when they may change the person's permissions. */
export async function personLockOf(db: DbService, nCaseid: unknown, caller: unknown, nUserid: unknown): Promise<PersonLock | null> {
  if (typeof nUserid !== 'string' || !nUserid) return 'unknown';
  if (sameId(nUserid, caller)) return 'self';
  const row = await firstRow(db, PERSON_TARGET_SQL, [nUserid, nCaseid, CASE_ADMIN_ROLE_ID]);
  if (!row) return 'unknown';
  if (row.isAdmin === true) return 'super_admin';
  if (!(Number(row.nHere) > 0)) return 'not_member';
  if (Number(row.nAdmin) > 0) return 'case_admin';
  return null;
}

/** The 403 body for a missing key (missingPeopleKey's answer). */
export function accessRefusalBody(missing: string): { message: string; cCode?: string; cKey?: string } {
  if (missing === NOT_CASE_ADMIN) return { message: 'Case Admin rights required' };
  return { message: ACCESS_DENIED[missing] ?? 'You do not have permission to do this in this case.', cCode: 'permission_denied', cKey: missing };
}

/** View case and every key, else the 403 already sent (true = refused). */
async function refusedKey(db: DbService, q: Record<string, unknown>, keys: readonly string[], res: Response): Promise<boolean> {
  const missing = await missingPeopleKey(db, q['nCaseid'], q['nMasterid'], keys);
  if (!missing) return false;
  res.status(403).json(accessRefusalBody(missing));
  return true;
}

/** The R2 (a) refusal when any role is the Case Admin role (true = refused). */
async function refusedCaseAdminRole(db: DbService, roles: readonly unknown[], res: Response): Promise<boolean> {
  for (const role of roles) {
    const ca = await isCaseAdminRole(db, role);
    if (ca === null) return !!res.status(403).json(CHECK_FAILED);
    if (ca) return !!res.status(403).json(CASE_ADMIN_ROLE_REFUSAL);
  }
  return false;
}

/** The R2 (b) refusal when the change turns on a key the caller lacks (true = refused). */
async function refusedNotHeld(gained: string[] | null, res: Response): Promise<boolean> {
  const refusal = notHeldRefusal(gained);
  return refusal ? !!res.status(403).json(refusal) : false;
}

/** The R4 refusal for the person (true = refused). */
async function refusedPerson(db: DbService, q: Record<string, unknown>, res: Response): Promise<boolean> {
  const lock = await personLockOf(db, q['nCaseid'], q['nMasterid'], q['nUserid']);
  if (!lock) return false;
  res.status(403).json({ message: PERSON_LOCKED[lock], cCode: 'person_locked', cLock: lock });
  return true;
}

/** The keys an override names: its key, or every key of its legacy module. */
async function overrideKeys(db: DbService, q: Record<string, unknown>): Promise<string[] | null> {
  if (typeof q['cKey'] === 'string' && q['cKey']) return [q['cKey'] as string];
  if (q['nPMid'] !== undefined && q['nPMid'] !== null && Number.isInteger(Number(q['nPMid']))) {
    return keyList(db, MODULE_KEYS_SQL, [Number(q['nPMid'])]);
  }
  return [];
}

/**
 * GET rolepermission, rolemodules, caserole/detail, caseroles/coverage, usermodules, usercatalogue, teamcatalogue,
 * teammodules: View case.
 */
@Injectable()
export class AccessReadMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    if (await refusedKey(this.db, req.method === 'GET' ? queryOf(req) : bodyOf(req), [], res)) return;
    next();
  }
}

/** POST rolebuilder: 'N' Create or copy role, 'E' Rename role, 'D' Remove role; never on the Case Admin role (R2). */
@Injectable()
export class AccessRoleBuilderMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const b = bodyOf(req);
    const key = b['permission'] === 'N' ? ACCESS.CREATE_ROLE : b['permission'] === 'E' ? ACCESS.RENAME_ROLE : b['permission'] === 'D' ? ACCESS.REMOVE_ROLE : null;
    if (!key) return next();
    if (await refusedKey(this.db, b, [key], res)) return;
    if (await refusedCaseAdminRole(this.db, [b['nRoleid'], b['nCopyRoleid']], res)) return;
    next();
  }
}

/**
 * POST caserole/save: a new role (no nRoleid) needs Create or copy role, an existing one Edit role permissions; never
 * the Case Admin role or a role based on it (R2 (a)); the keys turned on against the role (or the role a new one is
 * based on) must be the case admin's own (R2 (b)).
 */
@Injectable()
export class AccessRoleSaveMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const b = bodyOf(req);
    const isNew = !b['nRoleid'];
    if (await refusedKey(this.db, b, [isNew ? ACCESS.CREATE_ROLE : ACCESS.EDIT_ROLE], res)) return;
    if (await refusedCaseAdminRole(this.db, [b['nRoleid'], b['nBasedOnRoleid']], res)) return;
    if (!Array.isArray(b['jOn'])) return next();
    const after = (b['jOn'] as unknown[]).filter((k): k is string => typeof k === 'string');
    const was = isNew ? b['nBasedOnRoleid'] : b['nRoleid'];
    if (await refusedNotHeld(await keysGained(this.db, b['nCaseid'], b['nMasterid'], was, after), res)) return;
    next();
  }
}

/** POST caserole/reset: Reset role to default; never the Case Admin role; what the reset turns on must be held. */
@Injectable()
export class AccessRoleResetMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const b = bodyOf(req);
    if (await refusedKey(this.db, b, [ACCESS.RESET_ROLE], res)) return;
    if (await refusedCaseAdminRole(this.db, [b['nRoleid']], res)) return;
    const after = await keyList(this.db, GLOBAL_ROLE_KEYS_SQL, [b['nRoleid']]);
    const gained = after === null ? null : await keysGained(this.db, b['nCaseid'], b['nMasterid'], b['nRoleid'], after);
    if (await refusedNotHeld(gained, res)) return;
    next();
  }
}

/**
 * POST usercatalogueoverride (cKey) and useroverride (nPMid): Change a person's permissions, for anyone in the case but
 * a super admin, a case admin and themselves (R4); 'allow' and 'role' (back to the role) only for keys held (R2 (b)).
 */
@Injectable()
export class AccessPersonMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const b = bodyOf(req);
    if (await refusedKey(this.db, b, [ACCESS.PERSON_PERMS], res)) return;
    if (await refusedPerson(this.db, b, res)) return;
    if (b['cState'] === 'allow' || b['cState'] === 'role') {
      const keys = await overrideKeys(this.db, b);
      const gained = keys === null ? null : await keysGained(this.db, b['nCaseid'], b['nMasterid'], null, keys);
      if (await refusedNotHeld(gained, res)) return;
    }
    next();
  }
}

/**
 * POST resetpermission: the person branch needs Reset a person to role, the R4 person rule, and every key the reset can
 * give back held (R2 (b)); the role branch (no screen uses it) is a super admin's.
 */
@Injectable()
export class AccessPersonResetMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const b = bodyOf(req);
    if (b['nRoleid'] || !b['nUserid']) {
      return res.status(403).json({ message: 'Only a super admin can reset a role this way.', cCode: 'permission_denied' });
    }
    if (await refusedKey(this.db, b, [ACCESS.RESET_PERSON], res)) return;
    if (await refusedPerson(this.db, b, res)) return;
    const back = await keyList(this.db, PERSON_DENIED_KEYS_SQL, [b['nCaseid'], b['nUserid']]);
    const gained = back === null ? null : await keysGained(this.db, b['nCaseid'], b['nMasterid'], null, back);
    if (await refusedNotHeld(gained, res)) return;
    next();
  }
}

/**
 * POST teamcatalogueoverride (cKey) and teamoverride (nPMid): Change a team's permissions (a role key), for a team of
 * this case; 'allow' and 'role' only for keys held (R2 (b): a team change reaches the case admin's own team too).
 */
@Injectable()
export class AccessTeamMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const b = bodyOf(req);
    if (await refusedKey(this.db, b, [ACCESS.TEAM_PERMS], res)) return;
    if (!sameId(await caseOfTeam(this.db, b['nTeamid']), b['nCaseid'])) {
      return res.status(403).json({ message: 'This team is not in this case.', cCode: 'permission_denied' });
    }
    if (b['cState'] === 'allow' || b['cState'] === 'role') {
      const keys = await overrideKeys(this.db, b);
      const gained = keys === null ? null : await keysGained(this.db, b['nCaseid'], b['nMasterid'], null, keys);
      if (await refusedNotHeld(gained, res)) return;
    }
    next();
  }
}
