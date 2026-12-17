import { BadRequestException, ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { absentId, isUuidText } from '@app/api-kernel';
import { CASE_OBJECTS_ACCESS_SQL, CASE_OBJECTS_MAX_IDS, CaseObjectAccessRow, caseObjectsVerdict, isObjectId, objectIdList } from '@app/permissions';
import type { RowQueryDb } from '../../events/realtime-socket-access';

const logger = new Logger('IssueChangeGate');

/** The 500 of a failed look-up: fixed text, the database's error is logged only. */
export const CASE_OBJECT_CHECK_FAILED = 'Could not check access to this case';

/**
 * Task 19 change gate of the IssueController writes that name case objects by id (issue/deleteClaim,
 * issue/deletedemoissuedetail, issue/sequence, issue/claim/sequence). Runs before the SP:
 *  - the case of every id (lower-case object ids, see objectIdOf / objectIdsOf) is resolved on the server
 *    (CASE_OBJECTS_ACCESS_SQL[kind], @app/permissions case-object-change.ts);
 *  - the caller (the token user RealtimeAuthMiddleware set, never a body id) must be a platform admin
 *    (UserMaster.isAdmin) or an active member (TeamRelation cStatus 'A') of each of those cases whose access has not
 *    ended (always refused here, as this app's CASE_MEMBER_SQL does): the plan's minimum rule, as no guarded write
 *    route for issues, claims or a case's demo marks exists to copy;
 *  - 403 `refused` (this app's string body, as session-access-gate's refusals) for an unknown object, an object with
 *    no case or any one refused id; 500 CASE_OBJECT_CHECK_FAILED when the look-up fails.
 */
export async function assertCallerCanChangeCaseObjects(
  db: RowQueryDb,
  userId: unknown,
  kind: 'case' | 'issue' | 'claim',
  ids: string[],
  refused: string,
): Promise<void> {
  if (!isObjectId(userId)) throw new ForbiddenException(refused);
  let rows: CaseObjectAccessRow[];
  try {
    const res: any = await db.rowQuery(CASE_OBJECTS_ACCESS_SQL[kind], [userId, ids]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    rows = res.data;
  } catch (error) {
    logger.error(`${kind} access look-up failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException(CASE_OBJECT_CHECK_FAILED);
  }
  if (!caseObjectsVerdict(rows, ids, { refuseEnded: true }).allowed) throw new ForbiddenException(refused);
}

/** One object id from a body field, lower-cased: 400 `required` unless it is a UUID other than the nil one. */
export function objectIdOf(value: unknown, required: string): string {
  if (!isObjectId(value)) throw new BadRequestException(required);
  return value.toLowerCase();
}

export const MARK_ISSUES_MALFORMED = 'Malformed issue id';
export const MARK_LINK_REFUSED = 'You are not permitted to link this mark to issues of another case';

/**
 * Task 20 Addendum 13: the issues a mark write links, as et_realtime_handle_issue_detail reads them ('I' and 'U'): the
 * lead issue nLID (absent: none) and every cIidStr element's nIid (RIssueMapid rows; absent or []: none). Lower-cased
 * and de-duplicated, nLID first. 400 MARK_ISSUES_MALFORMED when cIidStr is not a list of at most CASE_OBJECTS_MAX_IDS
 * elements, an element is not an object or one id is not a UUID other than the nil one (the SP would fail on the cast,
 * store a NULL issue, or store a nil nLID, which et_realtime_handle_issue_master's delete reads as "delete this mark").
 */
export function markIssueIdsOf(body: { nLID?: unknown; cIidStr?: unknown } | undefined): string[] {
  const list = body?.cIidStr;
  if (list !== undefined && list !== null && (!Array.isArray(list) || list.length > CASE_OBJECTS_MAX_IDS)) {
    throw new BadRequestException(MARK_ISSUES_MALFORMED);
  }
  const ids: unknown[] = absentId(body?.nLID) ? [] : [body?.nLID];
  for (const row of Array.isArray(list) ? list : []) ids.push(row && typeof row === 'object' ? (row as Record<string, unknown>).nIid : undefined);
  if (!ids.every(isObjectId)) throw new BadRequestException(MARK_ISSUES_MALFORMED);
  return [...new Set((ids as string[]).map((id) => id.toLowerCase()))];
}

/**
 * Task 20 Addendum 13, before the mark SP: every issue in `ids` (markIssueIdsOf) must be an issue of `nCaseid`, the
 * mark's case, as CASE_OBJECTS_ACCESS_SQL.issue resolves it (the issue's nCaseid, else its claim's). One unknown issue or
 * one of another case refuses the whole write, admins included (a data rule, as the issue update's same-case rule):
 * 403 MARK_LINK_REFUSED; 500 CASE_OBJECT_CHECK_FAILED when the look-up fails. No ids: nothing to look up.
 */
export async function assertIssuesOfCase(db: RowQueryDb, userId: string, nCaseid: string, ids: string[]): Promise<void> {
  if (!ids.length) return;
  let rows: CaseObjectAccessRow[];
  try {
    const res: any = await db.rowQuery(CASE_OBJECTS_ACCESS_SQL.issue, [userId, ids]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    rows = res.data;
  } catch (error) {
    logger.error(`mark issues look-up failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException(CASE_OBJECT_CHECK_FAILED);
  }
  const caseOf = new Map<string, unknown>();
  for (const row of rows) if (typeof row?.nRefid === 'string') caseOf.set(row.nRefid.toLowerCase(), row.nCaseid);
  const target = nCaseid.toLowerCase();
  for (const id of ids) {
    const own = caseOf.get(id);
    if (!isUuidText(own) || own.toLowerCase() !== target) throw new ForbiddenException(MARK_LINK_REFUSED);
  }
}

/** The object ids of a list body (`field` of each row), lower-cased and de-duplicated: 400 `required` unless 1 to 500 object ids. */
export function objectIdsOf(rows: unknown, field: string, required: string): string[] {
  const ids = Array.isArray(rows) ? objectIdList(rows.map((row) => (row && typeof row === 'object' ? (row as Record<string, unknown>)[field] : undefined))) : null;
  if (!ids) throw new BadRequestException(required);
  return ids;
}
