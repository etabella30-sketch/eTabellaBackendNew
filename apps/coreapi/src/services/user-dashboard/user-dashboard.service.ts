import { DbService } from '@app/global/db/pg/db.service';
import { BadRequestException, Injectable, InternalServerErrorException } from '@nestjs/common';
import { activityFeedReq, dashInfoReq, endedCasesReq, userCaseListReq } from '../../interfaces/user-dashboard.interface';
import { ACTIVITY_FEED, ACTIVITY_PAGE_DEFAULT, ACTIVITY_PAGE_MAX, ACTIVITY_WINDOW_DAYS } from './activity-feed.query';
import { visibleDashSessions } from './dash-sessions-access';
import { effectiveZone, readCaseZones } from '../team/team-setup/access-limit-zone';
import { isCaseAccessEnforced } from '@app/global/case-access/case-access.interceptor';

/** The fields the dashboard's greyed card shows for a case the caller may not view (Case card plan C1 b, 2026-12-11). */
const GREY_CASE_FIELDS = ['nCaseid', 'cCasename', 'cCaseno', 'dUpdateDt', 'jPermission'] as const;

/**
 * Case card plan C1 (b) + owner 2026-12-11: a case where the caller's View case is off ("VC" in the row's deny list, the
 * same UserPermission row et_my_case_catalogue reads for that older key) stays on their list, to be shown greyed with a
 * "no access" message, but only with the greyed card's fields: its teams and its people are not sent. Any other shape
 * is passed through unchanged. Exported for tests.
 */
export function withoutUnviewableCaseDetail(data: any): any {
    if (!Array.isArray(data) || !Array.isArray(data[0])) return data;
    const shut = new Set<string>(data[0]
        .filter((c: any) => Array.isArray(c?.jPermission) && c.jPermission.includes('VC'))
        .map((c: any) => String(c.nCaseid)));
    if (!shut.size) return data;
    const out = [...data];
    out[0] = data[0].map((c: any) => shut.has(String(c?.nCaseid))
        ? Object.fromEntries(GREY_CASE_FIELDS.filter(k => k in c).map(k => [k, c[k]]))
        : c);
    if (Array.isArray(data[1])) {
        const shutTeams = new Set<string>(data[1].filter((t: any) => shut.has(String(t?.nCaseid))).map((t: any) => String(t.nTeamid)));
        out[1] = data[1].filter((t: any) => !shutTeams.has(String(t?.nTeamid)));
        if (Array.isArray(data[2])) {
            out[2] = data[2]
                .map((u: any) => Array.isArray(u?.teams) ? { ...u, teams: u.teams.filter((id: unknown) => !shutTeams.has(String(id))) } : u)
                .filter((u: any) => !Array.isArray(u?.teams) || u.teams.length > 0);
        }
    }
    return out;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const CURSOR_ID = /^[a-z]+:[0-9A-Za-z:-]{1,150}$/;

@Injectable()
export class UserDashboardService {


    constructor(private db: DbService) {

    }


    async getCaseList(body: userCaseListReq, isAdmin?: boolean): Promise<any> {
        // ref=4 → SP returns [casesPage, teams, users, totalCountRow]. The
        // 4th cursor is a single { nTotalCount } row that the frontend uses
        // to display the unpaginated total. See et_dashboard.sql.
        body.ref = 4;
        let res = await this.db.executeRef('dashboard', body);
        if (res.success) {
            return isAdmin === true ? res.data : withoutUnviewableCaseDetail(res.data);
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    /**
     * The dashboard's Activity feed: recent events across the caller's cases, newest first,
     * one page at a time (see activity-feed.query.ts for what counts and who may see it).
     * The caller is always the token's user; a page asks for one row more than it returns
     * to know whether another page exists.
     */
    async getActivity(query: activityFeedReq): Promise<{ items: any[]; nextBefore: { before: string; beforeId: string } | null; windowDays: number }> {
        if (!UUID.test(query.nMasterid || '')) throw new BadRequestException('Invalid user');
        const requested = Number(query.limit ?? ACTIVITY_PAGE_DEFAULT);
        const limit = Number.isInteger(requested) ? Math.min(ACTIVITY_PAGE_MAX, Math.max(1, requested)) : ACTIVITY_PAGE_DEFAULT;
        let before: string | null = null;
        if (query.before !== undefined && query.before !== null && query.before !== '') {
            const at = Date.parse(query.before);
            if (!Number.isFinite(at)) throw new BadRequestException('Invalid cursor');
            before = new Date(at).toISOString();
        }
        const beforeId = query.beforeId ? query.beforeId : null;
        if (beforeId && (!before || !CURSOR_ID.test(beforeId))) throw new BadRequestException('Invalid cursor');

        const result = await this.db.rowQuery(ACTIVITY_FEED, [query.nMasterid, limit + 1, before, beforeId, ACTIVITY_WINDOW_DAYS]);
        if (!result.success) throw new InternalServerErrorException('Unable to load activity');
        const rows: any[] = result.data ?? [];
        const items = rows.slice(0, limit);
        const last = items[items.length - 1];
        const nextBefore = rows.length > limit && last
            ? { before: new Date(last.occurredAt).toISOString(), beforeId: String(last.id) }
            : null;
        return { items, nextBefore, windowDays: ACTIVITY_WINDOW_DAYS };
    }


    /**
     * The cases where the caller's access has ended (the notice page lists them). Task 30 R2: with the release switch
     * off the limit is not enforced, so no case is reported as ended (read on every call; the database is not asked).
     */
    async getEndedCases(query: endedCasesReq): Promise<any> {
        if (!isCaseAccessEnforced()) return { msg: 1, jRows: [] };
        const res = await this.db.executeRef('user_endedcases', query);
        const page = res.success ? res.data?.[0]?.[0] : undefined;
        if (!page) return { msg: -1, value: 'Could not read the ended cases' };
        return this.withCaseZones(page);
    }

    /**
     * Task 27 fix round 1 (I1): every row gets cTimezone, the zone the card shows the last valid day in (the case zone,
     * else the server default, else UTC; as admin-dashboard.service). One query; a failed read leaves the page as is.
     */
    private async withCaseZones(page: any): Promise<any> {
        const rows: any[] = Array.isArray(page?.jRows) ? page.jRows : [];
        const ids = [...new Set(rows.map((r) => r?.nCaseid).filter((id: unknown): id is string => typeof id === 'string'))];
        if (!ids.length) return page;
        const zones = await readCaseZones(this.db, ids);
        if (!zones) return page;
        return { ...page, jRows: rows.map((r) => ({ ...r, cTimezone: effectiveZone(zones.get(String(r?.nCaseid).toLowerCase())) })) };
    }


    async getDashInfo(query: dashInfoReq, isAdmin?: boolean): Promise<any> {
        query.ref = 3;
        let res = await this.db.executeRef('dashboard_info', query);
        if (res.success) {
            // Task 20: cursor 2 lists every live session of every case; keep the ones the token user (nMasterid,
            // stamped by JwtMiddleware) may see under realtime-server's session rule (dash-sessions-access.ts).
            const data: any = res.data;
            if (Array.isArray(data) && data.length > 1) {
                return [data[0], await visibleDashSessions(this.db, query?.nMasterid, isAdmin, data[1]), ...data.slice(2)];
            }
            return res.data;
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


}
