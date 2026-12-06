import { ForbiddenException } from '@nestjs/common';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { DbService } from '@app/global/db/pg/db.service';
import { sameId } from './team-access';

/**
 * Task 27 fix round 2, I2 (owner 2026-12-06, "Yes, block it"): only a super admin may demote, deactivate or remove a
 * Case Admin. "Case Admin" is the notion of CASE_ADMIN_SQL / isCaseAdmin / CaseAdminMiddleware: a TeamRelation row of
 * the case with the Case Admin role, any cStatus. A caller who is not a super admin is refused before any SP runs when
 * the request would change such a person's role, make their row inactive or remove it. A Case Admin acting on
 * themselves is not refused (unchanged), and neither is any change to an ordinary member.
 * Defence in depth: 2026-12-06e_case_admin_target_team.up.sql refuses the same in et_user_team_management and
 * et_admin_case_teamsetup.
 */
export const CASE_ADMIN_TARGET_REFUSAL = 'A case admin cannot change or remove another case admin';

/** Every Case Admin of case $1 ($2 = CASE_ADMIN_ROLE_ID). */
export const CASE_ADMINS_OF_CASE_SQL =
    `SELECT DISTINCT "nUserid" FROM "TeamRelation" WHERE "nCaseid" = $1 AND "nRoleid" = $2`;

/** The Case Admins (of the team's case) with a row on team $1 ($2 = CASE_ADMIN_ROLE_ID). */
export const CASE_ADMINS_ON_TEAM_SQL =
    `SELECT DISTINCT tr."nUserid" FROM "TeamRelation" tr WHERE tr."nTeamid" = $1 AND EXISTS ` +
    `(SELECT 1 FROM "TeamRelation" ca WHERE ca."nCaseid" = tr."nCaseid" AND ca."nUserid" = tr."nUserid" AND ca."nRoleid" = $2)`;

/** The Case Admins of case $1 ($2 = CASE_ADMIN_ROLE_ID) with a row holding role $3. */
export const CASE_ADMINS_WITH_ROLE_SQL =
    `SELECT DISTINCT tr."nUserid" FROM "TeamRelation" tr WHERE tr."nCaseid" = $1 AND tr."nRoleid" = $3 AND EXISTS ` +
    `(SELECT 1 FROM "TeamRelation" ca WHERE ca."nCaseid" = tr."nCaseid" AND ca."nUserid" = tr."nUserid" AND ca."nRoleid" = $2)`;

/** The user ids a CASE_ADMINS_* query returns; null when the lookup fails (callers refuse: fail closed). */
export async function caseAdminIds(db: DbService, sql: string, params: unknown[]): Promise<string[] | null> {
    try {
        const res: any = await db.rowQuery(sql, params as any[]);
        if (!res?.success || !Array.isArray(res.data)) return null;
        return res.data.map((r: any) => r?.nUserid).filter((id: unknown): id is string => typeof id === 'string' && !!id);
    } catch {
        return null;
    }
}

/** The Case Admins of a case (any cStatus); null when the lookup fails. */
export function caseAdminsOfCase(db: DbService, nCaseid: string): Promise<string[] | null> {
    return caseAdminIds(db, CASE_ADMINS_OF_CASE_SQL, [nCaseid, CASE_ADMIN_ROLE_ID]);
}

/** True for a super admin request (JwtMiddleware sets req.isAdmin); a missing request is not one. */
export function isSuperAdminRequest(req: unknown): boolean {
    return !!(req as any)?.['isAdmin'];
}

/**
 * Throws the I2 refusal (403 { msg -1, value CASE_ADMIN_TARGET_REFUSAL }) when the lookup failed (null) or names a
 * Case Admin other than the caller. The caller's own id is never a target here (a Case Admin acting on themselves is
 * unchanged).
 */
export function refuseCaseAdminTargets(targets: readonly string[] | null, callerId: unknown): void {
    if (targets === null || targets.some((id) => !sameId(id, callerId as string))) {
        throw new ForbiddenException({ msg: -1, value: CASE_ADMIN_TARGET_REFUSAL });
    }
}

/** The user ids of an assignteam jUsers value: an array, or the JSON text et_admin_case_teamsetup also accepts. */
export function assignedUserIds(jUsers: unknown): string[] | null {
    let list: unknown = jUsers;
    if (typeof list === 'string') {
        try { list = JSON.parse(list); } catch { return null; }
    }
    if (!Array.isArray(list)) return null;
    return list.map((p: any) => (typeof p?.u === 'string' ? p.u : '')).filter(Boolean);
}
