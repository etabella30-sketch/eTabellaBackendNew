import { ForbiddenException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { sameId } from './team-access';

/**
 * Task 27 fix round 3 (C1, cross-case team writes): a team id in a case-admin request must be a team of the request's
 * case (body.nCaseid, the case CaseAdminMiddleware checked). et_teambuilder 'E' / 'D' and et_admin_case_teamsetup act on
 * the team id they are given, so coreapi checks it against TeamMaster before any SP runs. A team of another case and an
 * unknown team get the same answer, so the reply does not reveal that a team exists. A failed lookup refuses.
 * Defence in depth for et_teambuilder: 2026-12-06f_teambuilder_case_scope.up.sql.
 */
export const TEAM_NOT_FOUND = 'Team not found';

/** The case of team $1 (no row: no such team). */
export const TEAM_CASE_SQL = `SELECT "nCaseid" FROM "TeamMaster" WHERE "nTeamid" = $1`;

/** Every team of case $1. */
export const CASE_TEAMS_SQL = `SELECT "nTeamid" FROM "TeamMaster" WHERE "nCaseid" = $1`;

/** The C1 refusal: 403 { msg -1, value 'Team not found' }, for an unknown team, a team of another case, or a failed lookup. */
export function refuseTeam(): never {
    throw new ForbiddenException({ msg: -1, value: TEAM_NOT_FOUND });
}

/** The case of a team; null when there is no such team or the lookup fails. */
export async function caseOfTeam(db: DbService, nTeamid: unknown): Promise<string | null> {
    if (typeof nTeamid !== 'string' || !nTeamid) return null;
    try {
        const res: any = await db.rowQuery(TEAM_CASE_SQL, [nTeamid]);
        const c = res?.success && Array.isArray(res.data) ? res.data[0]?.nCaseid : null;
        return typeof c === 'string' && c ? c : null;
    } catch {
        return null;
    }
}

/** The team ids of a case, lowercased; null when the lookup fails. */
export async function teamsOfCase(db: DbService, nCaseid: unknown): Promise<string[] | null> {
    if (typeof nCaseid !== 'string' || !nCaseid) return null;
    try {
        const res: any = await db.rowQuery(CASE_TEAMS_SQL, [nCaseid]);
        if (!res?.success || !Array.isArray(res.data)) return null;
        return res.data.map((r: any) => r?.nTeamid).filter((t: unknown): t is string => typeof t === 'string' && !!t).map((t: string) => t.toLowerCase());
    } catch {
        return null;
    }
}

/** True when the team belongs to the case (ids compared case-insensitively); false on any failure. */
export async function teamInCase(db: DbService, nTeamid: unknown, nCaseid: unknown): Promise<boolean> {
    const c = await caseOfTeam(db, nTeamid);
    return !!c && sameId(c, nCaseid as string);
}
