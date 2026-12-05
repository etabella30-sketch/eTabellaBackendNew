import { ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { DOCLINK_OWNER_SESSION_ASSIGNED_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL, isObjectId } from '@app/permissions';
import type { DbService } from '../db/pg/db.service';
import type { CaseAccessGateService } from './case-access-gate';
import { assertCaseAccessLimit } from './case-access-assert';
import { assertCanReadCaseObjects, CASE_OBJECT_CHECK_FAILED, readableCaseObjectIds } from './case-object-change-gate';

const logger = new Logger('CaseObjectTeamRead');

/*
 * Task 20's "team only" read rule for a FACT or a DocLink read by its own id, after the route's own view rule (the
 * owner or a share recipient). The caller passes when ANY of:
 *  - a platform admin;
 *  - an ACTIVE member (TeamRelation cStatus 'A') of the object's case, resolved on the server (CASE_OBJECTS_ACCESS_SQL);
 *  - the object's OWNER, read on the server, who is assigned to a session of that case (fix round 2, owner 2026-12-05
 *    "Yes, own FACTs"; @app/permissions FACT_OWNER_SESSION_ASSIGNED_SQL / DOCLINK_OWNER_SESSION_ASSIGNED_SQL).
 * The access limit of the case (assertCaseAccessLimit) runs in every branch. Users:
 *  - fix round 1 / 2: coreapi navigation/sharedusers 'F' (shared-users-gate.ts), which runs assertCanReadCaseObjects
 *    itself and assertOwnFactBySessionAssignment on its refusal;
 *  - fix round 3 (B2; owner 2026-12-05 "Yes, same rule"): coreapi fact/factlinks, factcontact, factshared, facttask and
 *    realtime-server fact/detail (assertCanReadFactAsTeam: one FACT, refuse), realtime-server doclink/docdetail and
 *    doclink/docshared (teamReadableDocLinkIds: drop what fails).
 */

/** The read gate's own refusal (403 `{msg: -1, value: refused}`), not the access limit's 403 nor a 500. */
export function isCaseObjectRefusal(error: unknown, refused: string): boolean {
  if (!(error instanceof ForbiddenException)) return false;
  const body = error.getResponse() as { msg?: unknown; value?: unknown } | string;
  return typeof body === 'object' && body?.msg === -1 && body?.value === refused;
}

/**
 * Fix round 2's own-FACT step (owner "Yes, own FACTs"; moved here unchanged from coreapi shared-users-gate.ts in fix
 * round 3 so the FACT reads reuse it). FACT_OWNER_SESSION_ASSIGNED_SQL (@app/permissions case-membership.ts) reads, on
 * the server, the FACT's case and whether the token user is its owner (FactMaster."nUserid") AND is assigned to a session
 * of that case (the session-list rule's assignment path, with its ended test). Yes: the access limit of that case, as
 * every other branch (assertCaseAccessLimit; an assignment-only person has no TeamRelation row, so the existing ended
 * rule never ends them). No: the route's refusal. A failed look-up: 500 CASE_OBJECT_CHECK_FAILED, the error logged only.
 */
export async function assertOwnFactBySessionAssignment(
  db: Pick<DbService, 'rowQuery'>,
  gate: Pick<CaseAccessGateService, 'check'>,
  nMasterid: string,
  nFSid: string,
  refused: string,
): Promise<void> {
  let row: { nCaseid?: unknown; bOwnerAssigned?: unknown } | undefined;
  try {
    const res: any = await db.rowQuery(FACT_OWNER_SESSION_ASSIGNED_SQL, [nMasterid, nFSid]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    row = res.data[0];
  } catch (error) {
    logger.error(`own FACT look-up failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED });
  }
  if (row?.bOwnerAssigned !== true || !isObjectId(row.nCaseid)) throw new ForbiddenException({ msg: -1, value: refused });
  await assertCaseAccessLimit(gate, db, nMasterid, [{ nCaseid: row.nCaseid.toLowerCase() }], undefined, false);
}

/**
 * One FACT (`nFSid`), read by the token user `userId` after the route's view rule: assertCanReadCaseObjects (platform
 * admin or active member of the FACT's case, then the access limit), and on its own refusal only the own-FACT step
 * above, exactly as navigation/sharedusers 'F' runs them. Throws 403 `{msg: -1, value: refused}` (isCaseObjectRefusal)
 * for a refusal, also without a look-up when either id is not a uuid; the access limit's 403 `case_access_ended` / 503;
 * 500 CASE_OBJECT_CHECK_FAILED when a look-up fails. Each host maps these to the body its route already answers.
 */
export async function assertCanReadFactAsTeam(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  userId: unknown,
  nFSid: unknown,
  refused: string,
): Promise<void> {
  if (!isObjectId(userId) || !isObjectId(nFSid)) throw new ForbiddenException({ msg: -1, value: refused });
  const id = nFSid.toLowerCase();
  try {
    await assertCanReadCaseObjects(gate, db, userId, [{ kind: 'fact', ids: [id] }], refused);
  } catch (error) {
    if (!isCaseObjectRefusal(error, refused)) throw error;
    await assertOwnFactBySessionAssignment(db, gate, userId, id, refused);
  }
}

/**
 * The DocLinks among `ids` the token user `userId` may read under the rule above, in the order asked (lower case, no
 * duplicates); for a read that drops what fails (docdetail, and docshared's one id). readableCaseObjectIds keeps the
 * platform admin's and the active member's (and runs the access limit of their cases); for the ids it dropped,
 * DOCLINK_OWNER_SESSION_ASSIGNED_SQL keeps those the caller owns (DocMaster."nUserid") in a case they are assigned to a
 * session of, after the access limit of those cases. Unknown, caseless and foreign ids are dropped; none when the
 * caller is not a user id or nothing is asked (no look-up). A failed look-up is a 500 with CASE_OBJECT_CHECK_FAILED
 * (the error logged only); the access limit's 403 / 503 leave as they are.
 */
export async function teamReadableDocLinkIds(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  userId: unknown,
  ids: readonly unknown[],
): Promise<string[]> {
  const asked = [...new Set(ids.filter((id): id is string => isObjectId(id)).map((id) => id.toLowerCase()))];
  if (!isObjectId(userId) || !asked.length) return [];
  const kept = new Set(await readableCaseObjectIds(gate, db, 'docLink', userId, asked));
  const dropped = asked.filter((id) => !kept.has(id));
  if (dropped.length) {
    const owned = await ownDocLinksBySessionAssignment(db, userId, dropped);
    if (owned.length) {
      const cases = [...new Set(owned.map((row) => row.nCaseid))];
      await assertCaseAccessLimit(gate, db, userId, cases.map((nCaseid) => ({ nCaseid })), undefined, false);
      for (const row of owned) kept.add(row.nDocid);
    }
  }
  return asked.filter((id) => kept.has(id));
}

/** The DocLinks among `ids` the caller owns and is session-assigned in the case of (DOCLINK_OWNER_SESSION_ASSIGNED_SQL); 500 on failure. */
async function ownDocLinksBySessionAssignment(
  db: Pick<DbService, 'rowQuery'>,
  userId: string,
  ids: readonly string[],
): Promise<Array<{ nDocid: string; nCaseid: string }>> {
  let rows: Array<{ nRefid?: unknown; nCaseid?: unknown; bOwnerAssigned?: unknown }>;
  try {
    const res: any = await db.rowQuery(DOCLINK_OWNER_SESSION_ASSIGNED_SQL, [userId, ids]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    rows = res.data;
  } catch (error) {
    logger.error(`own DocLink look-up failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED });
  }
  const asked = new Set(ids);
  return rows
    .filter((row) => row?.bOwnerAssigned === true && isObjectId(row.nRefid) && isObjectId(row.nCaseid) && asked.has(row.nRefid.toLowerCase()))
    .map((row) => ({ nDocid: (row.nRefid as string).toLowerCase(), nCaseid: (row.nCaseid as string).toLowerCase() }));
}
