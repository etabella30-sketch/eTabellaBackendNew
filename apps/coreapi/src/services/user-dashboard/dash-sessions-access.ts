import { InternalServerErrorException, Logger } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { isObjectId } from '@app/permissions';

const logger = new Logger('DashSessionsAccess');

/**
 * Task 20: which of the sessions in $1 (uuid[]) user $2 may see. realtime-server's SESSIONS_ACCESS_BATCH_SQL
 * (apps/realtime-server/src/services/session/session-access-gate.ts), word for word (user-dashboard.dashinfo.access.spec.ts
 * compares them), so the dashboard's live-session list and session/list cannot disagree: assigned to the session
 * (RSessionDetail) or on its case's team (TeamRelation, any status), access to that case not ended, session not deleted.
 * Platform admins never reach it.
 */
export const DASH_SESSIONS_ACCESS_SQL = `SELECT r."nSesid" FROM "RSessionMaster" r
 WHERE r."nSesid" = ANY($1::uuid[]) AND r."dDelDt" IS NULL
   AND (EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $2
                  AND NOT public.et_case_access_ended($2, r."nCaseid"))
     OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $2
                  AND NOT public.et_case_access_ended($2, r."nCaseid")))`;

export const DASH_SESSIONS_CHECK_FAILED = 'Could not check access to these sessions';

/**
 * Cursor 2 of public.et_dashboard_info (every live session of every case) cut to the sessions `userId` (the token
 * user) may see, in the SP's order. A platform admin (`isAdmin === true`, from JwtMiddleware) keeps every row; no
 * rows: nothing is looked up. A row whose nSesid is not an object id is dropped. 500 with fixed text when the look-up
 * fails (the error is logged only), so no session row leaves on a fault.
 */
export async function visibleDashSessions<T extends { nSesid?: unknown }>(
    db: Pick<DbService, 'rowQuery'>,
    userId: unknown,
    isAdmin: boolean | undefined,
    rows: T[],
): Promise<T[]> {
    if (isAdmin === true) return rows;
    if (!Array.isArray(rows) || !rows.length) return Array.isArray(rows) ? rows : [];
    const ids = [...new Set(rows.map((row) => row?.nSesid).filter(isObjectId).map((id) => id.toLowerCase()))];
    if (!isObjectId(userId) || !ids.length) return [];
    let visible: Set<string>;
    try {
        const res: any = await db.rowQuery(DASH_SESSIONS_ACCESS_SQL, [ids, userId]);
        if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
        visible = new Set(res.data.map((row: any) => String(row?.nSesid ?? '').toLowerCase()));
    } catch (error) {
        logger.error(`dashboard session access lookup failed: ${(error as Error)?.message ?? error}`);
        throw new InternalServerErrorException({ msg: -1, value: DASH_SESSIONS_CHECK_FAILED });
    }
    return rows.filter((row) => isObjectId(row?.nSesid) && visible.has(row.nSesid.toLowerCase()));
}
