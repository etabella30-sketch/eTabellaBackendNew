import { BadRequestException, ForbiddenException, Injectable, ServiceUnavailableException } from '@nestjs/common';
import type { RowQuery } from '@app/api-kernel';
import { DbService } from '@app/global/db/pg/db.service';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { CASE_ACCESS_ENDED_CODE, CASE_ACCESS_ENDED_MESSAGE, callerTeamsOf, isUuidText } from '@app/permissions';
import { teamsOfCase } from '../team/team-case-scope';
import {
    CASE_OVERVIEW_SUMMARY_SP, OverviewScope, OverviewSummaryReq, OverviewWorkRow, SummaryJson,
} from '../../interfaces/case-overview.interface';

/** $1 = user, $2 = case: true when every active row's access end has passed (never for a super admin, not asked). */
export const CASE_ACCESS_ENDED_SQL = `SELECT public.et_case_access_ended($1::uuid, $2::uuid) AS "bEnded"`;

/**
 * A zone name as the IANA database writes them (Area/Location, UTC, Etc/GMT+5, EST5EDT): starts with a letter. An
 * offset such as '+05:30' is a zone to Intl but a POSIX zone to Postgres, which reads its sign the other way round.
 */
const ZONE_NAME = /^[A-Za-z][A-Za-z0-9_+-]*(?:\/[A-Za-z0-9_+-]+)*$/;
const DAY = /^\d{4}-\d{2}-\d{2}$/;

const caseAdminRequired = () => new ForbiddenException({ msg: -1, value: 'Case Admin rights required' });
const tryAgain = () => new ServiceUnavailableException({ msg: -1, value: 'Try again' });

/** A name Intl knows as a time zone (et_case_overview_summary raises on an unknown one; NULL would give 0 today). */
function isKnownTimeZone(tz: unknown): tz is string {
    if (typeof tz !== 'string' || tz.length > 64 || !ZONE_NAME.test(tz)) return false;
    try {
        new Intl.DateTimeFormat('en-US', { timeZone: tz });
        return true;
    } catch {
        return false;
    }
}

/** YYYY-MM-DD that is a real calendar day (2026-02-30 is not; Postgres would raise on it). */
function isRealDay(day: unknown): day is string {
    if (typeof day !== 'string' || !DAY.test(day)) return false;
    const d = new Date(`${day}T00:00:00Z`);
    return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === day;
}

/**
 * Admin > Case > Overview (plan .superpowers/sdd/2026-12-16-case-overview, Task 2): every count of the page for one
 * case, read by et_case_overview_summary. The function trusts the scope it is given, so the scope is decided here
 * from the signed-in user only (JwtMiddleware's nMasterid and isAdmin), never from the request:
 *  - super admin: the whole case (every team), whatever team rows they also have (Review Focus 5);
 *  - Case Admin of the case (active row) whose access has not ended: the case, and the work of their own active teams;
 *  - anyone else: 403 before the function runs.
 * Hard rule (2026-10-06): a team never sees another team's work, not even as counts. The work rows are filtered to
 * the scope's teams again after the function (second guard). A failed read is 503 "Try again"; no database text leaves.
 */
@Injectable()
export class CaseOverviewService {
    constructor(private readonly db: DbService) {}

    /** callerTeamsOf's RowQuery port over DbService; a failed read throws (503), never "no teams". */
    private readonly rows: RowQuery = {
        rows: async <R>(sql: string, params: readonly unknown[]): Promise<readonly R[]> => {
            const res = await this.db.rowQuery(sql, [...params]);
            if (!res?.success || !Array.isArray(res.data)) throw tryAgain();
            return res.data as R[];
        },
    };

    /** The caller's scope in the case. Throws ForbiddenException (not allowed) or ServiceUnavailableException (lookup failed). */
    async scopeOf(caseId: string, userId: string, isAdmin: boolean): Promise<OverviewScope> {
        if (!isUuidText(caseId)) throw new BadRequestException({ msg: -1, value: 'Choose a case' });
        if (isAdmin) {
            const teams = await teamsOfCase(this.db, caseId);
            if (!teams) throw tryAgain();
            return { scope: 'case', teamIds: [...new Set(teams)].sort() };
        }
        if (!isUuidText(userId) || !(await isCaseAdmin(this.db, caseId, userId))) throw caseAdminRequired();
        const ended = await this.db.rowQuery(CASE_ACCESS_ENDED_SQL, [userId, caseId]);
        if (!ended?.success || !Array.isArray(ended.data) || typeof ended.data[0]?.bEnded !== 'boolean') throw tryAgain();
        if (ended.data[0].bEnded) {
            // The body the case-access interceptor sends for an ended access, so the app says the same thing.
            throw new ForbiddenException({ message: CASE_ACCESS_ENDED_MESSAGE, cCode: CASE_ACCESS_ENDED_CODE, nCaseid: caseId });
        }
        const teams = await callerTeamsOf(this.rows, caseId, userId);
        return { scope: 'team', teamIds: [...teams].sort() };
    }

    async summary(q: OverviewSummaryReq, isAdmin: boolean): Promise<{ msg: 1; data: OverviewScope & SummaryJson }> {
        if (!isRealDay(q?.cDay)) throw new BadRequestException({ msg: -1, value: 'Invalid day' });
        if (!isKnownTimeZone(q.cTz)) throw new BadRequestException({ msg: -1, value: 'Unknown time zone' });

        const { scope, teamIds } = await this.scopeOf(q.nCaseid, q.nMasterid ?? '', isAdmin === true);
        const res = await this.db.executeRef(CASE_OVERVIEW_SUMMARY_SP, {
            nCaseid: q.nCaseid,
            bSuper: scope === 'case',
            jTeams: scope === 'case' ? [] : [...teamIds],
            cDay: q.cDay,
            cTz: q.cTz,
        });
        const json = res?.success ? res.data?.[0]?.[0]?.jSummary : null;
        if (!json || typeof json !== 'object') throw tryAgain();

        const allowed = new Set(teamIds);
        const work = (Array.isArray(json.work) ? json.work : []).filter((row: Partial<OverviewWorkRow> | null) =>
            typeof row?.nTeamid === 'string' && allowed.has(row.nTeamid.toLowerCase()));
        return {
            msg: 1,
            data: {
                scope, teamIds,
                documents: json.documents, pagination: json.pagination, realtime: json.realtime, people: json.people,
                work,
            },
        };
    }
}
