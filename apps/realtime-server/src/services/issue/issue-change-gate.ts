import { BadRequestException, ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL, CaseObjectAccessRow, caseObjectsVerdict, isObjectId, objectIdList } from '@app/permissions';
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

/** The object ids of a list body (`field` of each row), lower-cased and de-duplicated: 400 `required` unless 1 to 500 object ids. */
export function objectIdsOf(rows: unknown, field: string, required: string): string[] {
  const ids = Array.isArray(rows) ? objectIdList(rows.map((row) => (row && typeof row === 'object' ? (row as Record<string, unknown>)[field] : undefined))) : null;
  if (!ids) throw new BadRequestException(required);
  return ids;
}
