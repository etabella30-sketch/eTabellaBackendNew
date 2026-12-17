import { ForbiddenException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';

export const TEAM_NOT_IN_CASE_REFUSAL = 'Team not in case';

/** $1 case, $2 team: does the team belong to the case? */
export const TEAM_IN_CASE_SQL =
    `SELECT EXISTS (SELECT 1 FROM "TeamMaster" t WHERE t."nTeamid" = $2::uuid AND t."nCaseid" = $1::uuid) AS "bTeam"`;

/**
 * For permission/teamoverride and permission/teammodules when they name a team: CaseAdminMiddleware only proves the
 * caller administers nCaseid, not that the team belongs to it. 403 'Team not in case' for a team of another case or no
 * such team; 403 too when the look-up fails (fail closed). Runs before the procedure, which checks it again.
 */
export async function assertTeamInCase(db: DbService, nCaseid: string, nTeamid: string): Promise<void> {
    let row: { bTeam?: unknown } | undefined;
    try {
        const res: any = await db.rowQuery(TEAM_IN_CASE_SQL, [nCaseid, nTeamid]);
        if (!res?.success || !Array.isArray(res.data)) throw new Error('lookup failed');
        row = res.data[0];
    } catch {
        throw new ForbiddenException({ msg: -1, value: TEAM_NOT_IN_CASE_REFUSAL });
    }
    if (row?.bTeam !== true) throw new ForbiddenException({ msg: -1, value: TEAM_NOT_IN_CASE_REFUSAL });
}
