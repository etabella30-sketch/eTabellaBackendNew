import { BadRequestException, ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL, CaseObjectAccessRow, CaseObjectKind, caseObjectsVerdict, isObjectId } from '@app/permissions';
import type { DbService } from '../db/pg/db.service';
import type { CaseAccessGateService } from './case-access-gate';
import { assertCaseAccessLimit } from './case-access-assert';

const logger = new Logger('CaseObjectChangeGate');

/** The route's own words: the 400 for a missing / malformed id, the 403 for any refusal. */
export interface CaseObjectChangeText {
  readonly required: string;
  readonly refused: string;
}

/** Answer of the lookup failure (500): the coreapi create gates' text, never the database error. */
export const CASE_OBJECT_CHECK_FAILED = 'Could not check access to this case';

/**
 * Change gate for a JWT-app route that names one object of a case by its own id (Task 19: contact/contactdelete,
 * paginationdata/stoppagination, present/setup/scheduleDelete). Runs before any write:
 *  - 400 `{msg: -1, value: text.required}` unless `id` is a UUID other than the nil one (no lookup);
 *  - 403 `{msg: -1, value: text.refused}` unless the caller (`userId`, the token user JwtMiddleware stamped) is a
 *    platform admin or an active member (TeamRelation cStatus 'A') of the case the object is stored under
 *    (CASE_OBJECTS_ACCESS_SQL[kind], @app/permissions case-object-change.ts); an unknown object, or one with no case,
 *    is refused to non-admins;
 *  - 500 `{msg: -1, value: CASE_OBJECT_CHECK_FAILED}` when the lookup fails (the error is logged, never answered);
 *  - then the per-case access limit (assertCaseAccessLimit, switched by CASE_ACCESS_ENFORCE): an ended member gets
 *    the interceptor's 403 `case_access_ended`, a failed check its 503. Platform admins pass it, as everywhere.
 * The coreapi body shape of SECTION_CREATE_ACCESS_SQL's and TASK_CREATE_ACCESS_SQL's gates. Answers the object's case
 * (null only for an admin and an object without one).
 */
export async function assertCanChangeCaseObject(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  kind: CaseObjectKind,
  userId: unknown,
  id: unknown,
  text: CaseObjectChangeText,
): Promise<string | null> {
  if (!isObjectId(id)) throw new BadRequestException({ msg: -1, value: text.required });
  const refused = new ForbiddenException({ msg: -1, value: text.refused });
  if (!isObjectId(userId)) throw refused;
  const asked = [id.toLowerCase()];
  let rows: CaseObjectAccessRow[];
  try {
    const res: any = await db.rowQuery(CASE_OBJECTS_ACCESS_SQL[kind], [userId, asked]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    rows = res.data;
  } catch (error) {
    logger.error(`${kind} access lookup failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED });
  }
  const verdict = caseObjectsVerdict(rows, asked, { refuseEnded: false });
  if (!verdict.allowed) throw refused;
  await assertCaseAccessLimit(gate, db, userId, verdict.cases.map((nCaseid) => ({ nCaseid })), undefined, verdict.isAdmin);
  return verdict.cases[0] ?? null;
}
