import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { VIEW_CASE, caseAllows } from '../case/case-card.middleware';
import { caseOfTeam } from '../../services/team/team-case-scope';
import { anyAccessDay } from '../../services/team/team-setup/case-members-import';
import { roleGrantRefusal } from '../permission/role-grant-guard';

/** The People and teams card's keys (PermissionCatalogue, plan 2026-12-11-people-and-teams-card). */
export const PEOPLE = {
  ADD_EXISTING: 'people.add_existing_user_to_case',
  CREATE_USER: 'people.create_new_user',
  EDIT_USER: 'people.edit_user',
  SET_PASSWORD: 'people.set_a_users_password',
  SET_ACCESS_END: 'people.set_access_end_date',
  REMOVE_USER: 'people.remove_user_from_case',
  CREATE_TEAM: 'people.create_team',
  EDIT_TEAM: 'people.edit_team',
  MOVE_USER: 'people.move_user_between_teams',
  DELETE_TEAM: 'people.delete_team',
} as const;

/** A role change of a member (Roles and access card); checked here so the routes this card closes have no hole. */
export const CHANGE_USER_ROLE = 'access.change_a_users_role';

/** The refusal sentence of each key; the front end adds who can give access. */
export const PEOPLE_DENIED: Record<string, string> = {
  [VIEW_CASE]: 'You do not have permission to view this case.',
  [PEOPLE.ADD_EXISTING]: 'You do not have permission to add people to this case.',
  [PEOPLE.CREATE_USER]: 'You do not have permission to create new users.',
  [PEOPLE.EDIT_USER]: 'You do not have permission to edit people in this case.',
  [PEOPLE.SET_PASSWORD]: "You do not have permission to set people's passwords in this case.",
  [PEOPLE.SET_ACCESS_END]: 'You do not have permission to set access end dates in this case.',
  [PEOPLE.REMOVE_USER]: 'You do not have permission to remove people from this case.',
  [PEOPLE.CREATE_TEAM]: 'You do not have permission to create teams in this case.',
  [PEOPLE.EDIT_TEAM]: 'You do not have permission to edit teams in this case.',
  [PEOPLE.MOVE_USER]: 'You do not have permission to move people between teams in this case.',
  [PEOPLE.DELETE_TEAM]: 'You do not have permission to delete teams in this case.',
  [CHANGE_USER_ROLE]: "You do not have permission to change people's roles in this case.",
};

/** missingPeopleKey's answer for someone who is not an active Case Admin of the case. */
export const NOT_CASE_ADMIN = 'not_case_admin';

/**
 * The first key the person lacks in the case, View case first, then `keys` in order; NOT_CASE_ADMIN when they are not an
 * active Case Admin of the case (or an id is missing); null when everything is on. A failed check counts as off.
 */
export async function missingPeopleKey(db: DbService, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<string | null> {
  if (typeof nCaseid !== 'string' || !nCaseid || typeof nUserid !== 'string' || !nUserid) return NOT_CASE_ADMIN;
  if (!(await isCaseAdmin(db, nCaseid, nUserid))) return NOT_CASE_ADMIN;
  for (const key of [VIEW_CASE, ...keys.filter((k) => k !== VIEW_CASE)]) {
    if (!(await caseAllows(db, nCaseid, nUserid, key))) return key;
  }
  return null;
}

/** The 403 body for missingPeopleKey's answer: 'Case Admin rights required' as before, else the key's sentence. */
export function peopleRefusalBody(missing: string): { message: string; cCode?: string; cKey?: string } {
  if (missing === NOT_CASE_ADMIN) return { message: 'Case Admin rights required' };
  return { message: PEOPLE_DENIED[missing] ?? 'You do not have permission to do this in this case.', cCode: 'permission_denied', cKey: missing };
}

async function checkKeys(db: DbService, nCaseid: unknown, nUserid: unknown, keys: readonly string[], res: Response, next: NextFunction) {
  const missing = await missingPeopleKey(db, nCaseid, nUserid, keys);
  if (missing) return res.status(403).json(peopleRefusalBody(missing));
  next();
}

const bodyOf = (req: Request) => (req.body ?? {}) as Record<string, unknown>;
const UUID_TEXT = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const queryOf = (req: Request) => (req.query ?? {}) as Record<string, unknown>;

/** `POST team-setup/teambuilder`: 'N' needs Create team, 'E' Edit team. Any other value goes on to the service, which refuses it. */
@Injectable()
export class PeopleTeamMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = bodyOf(req);
    const key = body['permission'] === 'N' ? PEOPLE.CREATE_TEAM : body['permission'] === 'E' ? PEOPLE.EDIT_TEAM : null;
    if (!key) return next();
    return checkKeys(this.db, body['nCaseid'], body['nMasterid'], [key], res, next);
  }
}

/**
 * `POST team-setup/teamdelete`: Delete team, checked in the case the team belongs to (TeamMaster), never the case the
 * request names. An unknown team goes on to the service, which refuses it before the procedure.
 */
@Injectable()
export class PeopleTeamDeleteMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = bodyOf(req);
    const nCaseid = await caseOfTeam(this.db, body['nTeamid']);
    if (!nCaseid) return next();
    return checkKeys(this.db, nCaseid, body['nMasterid'], [PEOPLE.DELETE_TEAM], res, next);
  }
}

/** `GET team-data/teamlist`, `team-setup/accesslimits`, `team-setup/members/export`: View case. */
@Injectable()
export class PeopleReadMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const query = queryOf(req);
    return checkKeys(this.db, query['nCaseid'], query['nMasterid'], [], res, next);
  }
}

/**
 * `GET team-setup/members/find` (Add existing user by the exact email, 2026-12-11): View case and Add existing user to
 * case. The lookup answers what Import already tells a case admin who holds the same key, nothing more.
 */
@Injectable()
export class PeopleFindMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const query = queryOf(req);
    return checkKeys(this.db, query['nCaseid'], query['nMasterid'], [PEOPLE.ADD_EXISTING], res, next);
  }
}

/** `POST team-setup/accesslimit`: Set access end date. */
@Injectable()
export class PeopleAccessLimitMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = bodyOf(req);
    return checkKeys(this.db, body['nCaseid'], body['nMasterid'], [PEOPLE.SET_ACCESS_END], res, next);
  }
}

/** `POST team-setup/members/bulk-add`: Add existing user to case, and Set access end date when a row has an access end. */
@Injectable()
export class PeopleImportMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = bodyOf(req);
    const rows = Array.isArray(body['jRows']) ? (body['jRows'] as any[]) : [];
    const keys: string[] = [PEOPLE.ADD_EXISTING];
    if (anyAccessDay(rows.filter((r) => r && typeof r === 'object'))) keys.push(PEOPLE.SET_ACCESS_END);
    return checkKeys(this.db, body['nCaseid'], body['nMasterid'], keys, res, next);
  }
}

/** Every membership row of a case, any status: et_admin_case_teamsetup removes every row a request leaves out. */
export const CASE_MEMBERSHIP_SQL = `SELECT "nUserid", "nTeamid" FROM "TeamRelation" WHERE "nCaseid" = $1`;

export interface MembershipChanges { added: string[]; removed: string[]; moved: string[] }

/** What an assignteam list changes against the case's membership: people added, left out (removed) and on another team. */
export function membershipChanges(
  before: ReadonlyArray<{ nUserid: string; nTeamid: string }>,
  after: ReadonlyArray<{ u: string; t: string }>,
): MembershipChanges {
  const low = (v: unknown) => String(v ?? '').toLowerCase();
  const was = new Map(before.map((r) => [low(r.nUserid), low(r.nTeamid)]));
  const now = new Map<string, string>();
  for (const p of after) if (!now.has(low(p.u))) now.set(low(p.u), low(p.t));
  const added: string[] = [];
  const moved: string[] = [];
  for (const [u, t] of now) {
    if (!was.has(u)) added.push(u);
    else if (was.get(u) !== t) moved.push(u);
  }
  const removed = [...was.keys()].filter((u) => !now.has(u));
  return { added, removed, moved };
}

/** The keys an assignteam change needs, one per kind of change. */
export function membershipKeys(c: MembershipChanges): string[] {
  const keys: string[] = [];
  if (c.added.length) keys.push(PEOPLE.ADD_EXISTING);
  if (c.removed.length) keys.push(PEOPLE.REMOVE_USER);
  if (c.moved.length) keys.push(PEOPLE.MOVE_USER);
  return keys;
}

/**
 * `POST team-setup/assignteam` (a full-replacement list): the keys of what the list changes against the case's
 * membership. A list the service cannot read goes on to it (it refuses); a membership that cannot be read is refused.
 */
@Injectable()
export class PeopleAssignMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = bodyOf(req);
    const jUsers = body['jUsers'];
    if (!Array.isArray(jUsers) || jUsers.some((p) => !p || typeof p !== 'object')) return next();
    const nCaseid = body['nCaseid'];
    if (typeof nCaseid !== 'string' || !nCaseid) return res.status(403).json(peopleRefusalBody(NOT_CASE_ADMIN));
    let before: any = null;
    try {
      before = await this.db.rowQuery(CASE_MEMBERSHIP_SQL, [nCaseid]);
    } catch {
      before = null;
    }
    if (!before?.success || !Array.isArray(before.data)) {
      return res.status(403).json({ message: 'Your permissions could not be checked. Try again.', cCode: 'permission_denied' });
    }
    const changes = membershipChanges(before.data, jUsers as Array<{ u: string; t: string }>);
    const missing = await missingPeopleKey(this.db, nCaseid, body['nMasterid'], membershipKeys(changes));
    if (missing) return res.status(403).json(peopleRefusalBody(missing));
    // Roles and access card (owner R2): the role of someone new must not be the Case Admin role (or one based on it),
    // and the case admin must hold every key of it. A member's r is not read by et_admin_case_teamsetup (their role stays).
    const added = new Set(changes.added);
    const roles = new Set<string>();
    for (const p of jUsers as Array<Record<string, unknown>>) {
      // An r that is not a UUID is refused by the request DTO with a 400, before any procedure.
      if (added.has(String(p['u'] ?? '').toLowerCase()) && typeof p['r'] === 'string' && UUID_TEXT.test(p['r'])) roles.add(p['r'].toLowerCase());
    }
    for (const r of roles) {
      const refusal = await roleGrantRefusal(this.db, nCaseid, body['nMasterid'], r, null);
      if (refusal) return res.status(403).json(refusal);
    }
    next();
  }
}

/**
 * Owner P2 (2026-12-11): whose account (name, email, time zone, password) a case admin may change. The person's
 * TeamRelation rows: $1 person, $2 the case, $3 the Case Admin role. Any status counts: an inactive row in another case
 * can become active again, and the account change would follow them there.
 */
export const ACCOUNT_SCOPE_SQL = `SELECT count(*) FILTER (WHERE "nCaseid" <> $2)::int AS "nOther", count(*) FILTER (WHERE "nCaseid" = $2)::int AS "nHere", count(*) FILTER (WHERE "nCaseid" = $2 AND "nRoleid" = $3)::int AS "nAdmin" FROM "TeamRelation" WHERE "nUserid" = $1`;

export interface AccountScope { nOther: number; nHere: number; nAdmin: number }
export type AccountLock = 'super_admin' | 'case_admin' | 'other_cases' | 'not_member' | 'unknown';

/** Why a case admin may not change this person's account; the front end shows the same sentence before the click. */
export const ACCOUNT_LOCKED: Record<AccountLock, string> = {
  super_admin: "Only a super admin can change a super admin's account.",
  case_admin: "Only a super admin can change a case admin's account.",
  other_cases: "Only a super admin can change this person's account: they are also in another case.",
  not_member: 'You can only change the account of someone in this case.',
  unknown: "This person's account could not be checked. Try again.",
};

/** The lock on a person's account for a case admin of the case, or null when they may change it (P2 (a)). */
export function accountLockOf(target: { isAdmin?: unknown } | null | undefined, scope: AccountScope | null | undefined): AccountLock | null {
  if (target?.isAdmin === true) return 'super_admin';
  if (!scope) return 'unknown';
  if (!(Number(scope.nHere) > 0)) return 'not_member';
  if (Number(scope.nAdmin) > 0) return 'case_admin';
  if (Number(scope.nOther) > 0) return 'other_cases';
  return null;
}

/** The person's AccountScope in the case; null when it cannot be read (the caller refuses: fail closed). */
export async function readAccountScope(db: DbService, nUserid: unknown, nCaseid: unknown, caseAdminRoleId: string): Promise<AccountScope | null> {
  if (typeof nUserid !== 'string' || !nUserid || typeof nCaseid !== 'string' || !nCaseid) return null;
  try {
    const res: any = await db.rowQuery(ACCOUNT_SCOPE_SQL, [nUserid, nCaseid, caseAdminRoleId]);
    const r = res?.success && Array.isArray(res.data) ? res.data[0] : null;
    return r ? { nOther: Number(r.nOther) || 0, nHere: Number(r.nHere) || 0, nAdmin: Number(r.nAdmin) || 0 } : null;
  } catch {
    return null;
  }
}

/**
 * The People page list (People card, 2026-12-11): every member of case $1 ($2 the Case Admin role) with their name,
 * email, team and role, and what accountLockOf needs. Only the lock leaves the server, never which other cases a
 * person is in (Export already gives a case admin the members' names and emails).
 */
export const CASE_PEOPLE_SQL = `SELECT tr."nUserid", u."cFname", u."cLname", u."cEmail", tr."nTeamid", tr."nRoleid", r."cRole", coalesce(u."isAdmin", false) AS "isAdmin", (SELECT count(*) FROM "TeamRelation" o WHERE o."nUserid" = tr."nUserid" AND o."nCaseid" <> $1)::int AS "nOther", (tr."nRoleid" = $2) AS "bCaseAdmin" FROM "TeamRelation" tr JOIN "UserMaster" u ON u."nUserid" = tr."nUserid" LEFT JOIN "RoleMaster" r ON r."nRoleid" = tr."nRoleid" WHERE tr."nCaseid" = $1 ORDER BY lower(u."cFname"), lower(u."cLname")`;

/**
 * Add existing user (2026-12-11): the accounts with the exact email $1 (already trimmed and lower case), at most two
 * (two = ambiguous, as Import says), each with its status and whether it is in case $2. The user search
 * (team-data/userlist) gives a case admin only the case's own members, so a case admin finds a person by email only.
 */
export const CASE_FIND_SQL = `SELECT u."nUserid", u."cFname", u."cLname", u."cEmail", u."cStatus", EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = $2 AND tr."nUserid" = u."nUserid") AS "bMember" FROM "UserMaster" u WHERE lower(btrim(u."cEmail")) = $1 LIMIT 2`;

/** What the email lookup found: only 'found' carries the person (id, name, email). */
export type CaseFindResult = 'found' | 'not_found' | 'ambiguous' | 'inactive' | 'member';

/** One person of the People page list. */
export interface CasePerson {
  nUserid: string; cFname: string | null; cLname: string | null; cEmail: string | null;
  nTeamid: string | null; nRoleid: string | null; cRole: string | null; cLock: AccountLock | null;
}
