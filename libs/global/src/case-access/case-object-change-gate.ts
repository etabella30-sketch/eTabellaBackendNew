import { BadRequestException, ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import {
  CASE_OBJECTS_ACCESS_SQL, CASE_OBJECTS_CASE_ADMIN_SQL, CaseAdminObjectKind, CaseObjectAccessRow, CaseObjectKind, caseObjectsVerdict, isObjectId,
} from '@app/permissions';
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
 * present/setup/scheduleDelete; paginationdata/stoppagination moved to assertCaseAdminOfCaseObject in Task 21).
 * Runs before any write:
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
  return changeGate(gate, db, kind, CASE_OBJECTS_ACCESS_SQL[kind], false, userId, id, text);
}

/**
 * Task 21: change gate for an object whose change is a Case Admin / platform admin action (owner 2026-12-05:
 * paginationdata/stoppagination). assertCanChangeCaseObject's steps and answers, except that a non-admin must hold the
 * Case Admin role (CASE_ADMIN_ROLE_ID, @app/permissions case-admin.ts) on an active TeamRelation row (cStatus 'A') of
 * the object's case (CASE_OBJECTS_CASE_ADMIN_SQL[kind]); an ordinary member gets the route's 403. The access limit
 * (not ended) follows as there. Answers the object's case (null only for an admin and an object without one).
 */
export async function assertCaseAdminOfCaseObject(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  kind: CaseAdminObjectKind,
  userId: unknown,
  id: unknown,
  text: CaseObjectChangeText,
): Promise<string | null> {
  return changeGate(gate, db, kind, CASE_OBJECTS_CASE_ADMIN_SQL[kind], true, userId, id, text);
}

/** The one change gate behind both: 400 → look-up (500 on failure) → verdict (403) → access limit. */
async function changeGate(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  kind: CaseObjectKind,
  sql: string,
  requireCaseAdmin: boolean,
  userId: unknown,
  id: unknown,
  text: CaseObjectChangeText,
): Promise<string | null> {
  if (!isObjectId(id)) throw new BadRequestException({ msg: -1, value: text.required });
  const refused = new ForbiddenException({ msg: -1, value: text.refused });
  if (!isObjectId(userId)) throw refused;
  const asked = [id.toLowerCase()];
  const rows = await objectRows(db, kind, sql, userId, asked);
  const verdict = caseObjectsVerdict(rows, asked, { refuseEnded: false, requireCaseAdmin });
  if (!verdict.allowed) throw refused;
  await assertCaseAccessLimit(gate, db, userId, verdict.cases.map((nCaseid) => ({ nCaseid })), undefined, verdict.isAdmin);
  return verdict.cases[0] ?? null;
}

/** CASE_OBJECTS_ACCESS_SQL[kind] for (userId, ids); 500 with fixed text when it fails (the error is logged only). */
async function caseObjectRows(db: Pick<DbService, 'rowQuery'>, kind: CaseObjectKind, userId: string, ids: readonly string[]): Promise<CaseObjectAccessRow[]> {
  return objectRows(db, kind, CASE_OBJECTS_ACCESS_SQL[kind], userId, ids);
}

/** One CASE_OBJECTS look-up `sql` for (userId, ids); 500 with fixed text when it fails (the error is logged only). */
async function objectRows(db: Pick<DbService, 'rowQuery'>, kind: CaseObjectKind, sql: string, userId: string, ids: readonly string[]): Promise<CaseObjectAccessRow[]> {
  try {
    const res: any = await db.rowQuery(sql, [userId, ids]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    return res.data;
  } catch (error) {
    logger.error(`${kind} access lookup failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED });
  }
}

/** The objects of one kind a read names: lower-case object ids (jsonIdList / pgArrayIdList / isObjectId). */
export interface CaseObjectIds {
  readonly kind: CaseObjectKind;
  readonly ids: readonly string[];
}

/**
 * Read gate for a JWT-app route that names objects of a case by their own ids (Task 20: individual/tabinfo,
 * assign/file_metadata, export/getfiledata, navigation/sharedusers 'W', upload/ocrdata, contact/getcontactdetail,
 * weblink/getweblinklist, batch/getbatchlogdetail). The change gate's rule, run before the SP: every id of every kind
 * must resolve (CASE_OBJECTS_ACCESS_SQL[kind]) to a case the caller (`userId`, the token user JwtMiddleware stamped)
 * is an active member of (TeamRelation cStatus 'A'), unless the caller is a platform admin; one refused, unknown or
 * caseless id refuses the whole request (403 `{msg: -1, value: refused}`), as does a request naming nothing (the hosts
 * answer an empty list themselves before asking); a failed look-up is a 500 with CASE_OBJECT_CHECK_FAILED; then the
 * per-case access limit (assertCaseAccessLimit) on every case resolved. Answers the distinct cases.
 */
export async function assertCanReadCaseObjects(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  userId: unknown,
  objects: readonly CaseObjectIds[],
  refused: string,
): Promise<readonly string[]> {
  const refusal = new ForbiddenException({ msg: -1, value: refused });
  if (!isObjectId(userId)) throw refusal;
  const asked = objects.filter((group) => group.ids.length > 0);
  if (!asked.length) throw refusal;
  const cases = new Set<string>();
  let isAdmin = true;
  for (const group of asked) {
    const verdict = caseObjectsVerdict(await caseObjectRows(db, group.kind, userId, group.ids), group.ids, { refuseEnded: false });
    if (!verdict.allowed) throw refusal;
    isAdmin = isAdmin && verdict.isAdmin;
    for (const nCaseid of verdict.cases) cases.add(nCaseid);
  }
  await assertCaseAccessLimit(gate, db, userId, [...cases].map((nCaseid) => ({ nCaseid })), undefined, isAdmin);
  return [...cases];
}

/**
 * The filter form of assertCanReadCaseObjects, for a read that drops what the caller may not see instead of refusing
 * the request (Task 20 fix round 1, review I1: coreapi doclink/docdetail, whose answer for "nothing you may read" is
 * the SP's empty result). Same rule, per id: kept when the caller (`userId`, the token user) is a platform admin, or the
 * id resolves (CASE_OBJECTS_ACCESS_SQL[kind]) to a case the caller is an active member of (TeamRelation cStatus 'A');
 * an unknown, caseless or foreign id is dropped. Then the per-case access limit (assertCaseAccessLimit) on the cases
 * of the ids kept: an ended member gets its 403 `case_access_ended` while the limit is on. Answers the ids kept, in
 * the order asked (lower case, no duplicates); none when the caller is not a user id or nothing is asked (no look-up).
 * A failed look-up is a 500 with CASE_OBJECT_CHECK_FAILED (the error is logged only).
 */
export async function readableCaseObjectIds(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  kind: CaseObjectKind,
  userId: unknown,
  ids: readonly string[],
): Promise<string[]> {
  const asked = [...new Set(ids.filter((id) => isObjectId(id)).map((id) => id.toLowerCase()))];
  if (!isObjectId(userId) || !asked.length) return [];
  const rows = await caseObjectRows(db, kind, userId, asked);
  const isAdmin = rows.length > 0 && rows.every((row) => row?.bAdmin === true);
  const kept: string[] = [];
  const cases = new Set<string>();
  for (const id of asked) {
    const verdict = caseObjectsVerdict(rows, [id], { isAdmin, refuseEnded: false });
    if (!verdict.allowed) continue;
    kept.push(id);
    for (const nCaseid of verdict.cases) cases.add(nCaseid);
  }
  if (kept.length) await assertCaseAccessLimit(gate, db, userId, [...cases].map((nCaseid) => ({ nCaseid })), undefined, isAdmin);
  return kept;
}

/**
 * The per-case access limit alone, for a read whose own rule already allowed the caller and that asks no case
 * membership. Resolves the cases of `ids` (CASE_OBJECTS_ACCESS_SQL[kind]; an unknown or caseless object adds none)
 * and runs assertCaseAccessLimit on them (an ended caller gets the interceptor's 403 `case_access_ended`; a platform
 * admin passes). Membership is NOT asked, so it must never be a read's only case check: since Task 20 fix round 1
 * (review I1) no route calls it (navigation/sharedusers 'D' and 'F' now run assertCanReadCaseObjects). A failed
 * look-up is a 500 with CASE_OBJECT_CHECK_FAILED. Answers the distinct cases.
 */
export async function assertCaseObjectsWithinLimit(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  kind: CaseObjectKind,
  userId: string,
  ids: readonly string[],
): Promise<readonly string[]> {
  const rows = await caseObjectRows(db, kind, userId, ids);
  const cases = [...new Set(rows.map((row) => row?.nCaseid).filter((id): id is string => isObjectId(id)).map((id) => id.toLowerCase()))];
  if (!cases.length) return cases;
  const isAdmin = rows.length > 0 && rows.every((row) => row?.bAdmin === true);
  await assertCaseAccessLimit(gate, db, userId, cases.map((nCaseid) => ({ nCaseid })), undefined, isAdmin);
  return cases;
}
