import { callerOf } from '@app/api-kernel';
import { caseAccessException, isCaseAccessEnforced } from '@app/global/case-access/case-access.interceptor';
import { callerIsAdminOf } from '@app/global/case-access/case-access-assert';

/**
 * Task 31 fix round 2 (fix1-M6; owner 2026-12-06 presentations "Yes, team only"). GET present/remark/list and GET
 * present/setup/getType answer platform code tables (Codemaster categories 20 and 18) and the legacy presenter calls
 * them with no case id, so the gate has no case to check. The handler requires a platform admin or a person on some
 * team: an ACTIVE TeamRelation row, and while CASE_ACCESS_ENFORCE is on, one whose access has not ended. Anyone else
 * signed in gets the gate's 403 body; a failed look-up is 503. A request that names nCaseid is also checked for that
 * case by the interceptor (the queries are typed).
 */
export const ANY_ACTIVE_TEAM_ROW_SQL =
  `SELECT EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nUserid" = $1::uuid AND t."cStatus" = 'A') AS "bMember"`;
export const ANY_OPEN_TEAM_ROW_SQL =
  `SELECT EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nUserid" = $1::uuid AND t."cStatus" = 'A' ` +
  `AND NOT public.et_case_access_ended($1::uuid, t."nCaseid")) AS "bMember"`;

export interface CodeTableDb {
  rowQuery(text: string, params: unknown[]): Promise<any>;
}

export async function assertTeamMemberForCodeTable(db: CodeTableDb, req: unknown, enforced: () => boolean = isCaseAccessEnforced): Promise<void> {
  const caller = callerOf(req);
  if (!caller) throw caseAccessException({ kind: 'no_access' } as any)!;
  if (callerIsAdminOf(req) === true) return;
  let bMember: unknown;
  try {
    const res = await db.rowQuery(enforced() ? ANY_OPEN_TEAM_ROW_SQL : ANY_ACTIVE_TEAM_ROW_SQL, [caller.userId]);
    bMember = res?.success && Array.isArray(res.data) ? res.data[0]?.bMember : undefined;
  } catch {
    bMember = undefined;
  }
  if (typeof bMember !== 'boolean') throw caseAccessException({ kind: 'unavailable' })!;
  if (!bMember) throw caseAccessException({ kind: 'no_access' } as any)!;
}
