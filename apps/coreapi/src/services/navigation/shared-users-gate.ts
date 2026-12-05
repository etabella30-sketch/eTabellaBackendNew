import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanReadCaseObjects, assertOwnFactBySessionAssignment, CaseAccessGateService, isCaseObjectRefusal } from '@app/global/case-access';
import { CaseObjectKind, DOCLINK_VIEW_CHECK_FAILED, isObjectId } from '@app/permissions';
import { viewableDocLinkIds } from '../doclink/doclink-access';
import { assertCanViewFact } from '../fact/fact-access';

export const SHARED_USERS_REQUIRED = 'An id and a type (D, F or W) are required';
export const SHARED_USERS_DOCLINK_REFUSED = 'You are not permitted to read this DocLink';
export const SHARED_USERS_FACT_REFUSED = 'You are not permitted to view this fact';
export const SHARED_USERS_WEBLINK_REFUSED = 'You are not permitted to read this web link';

/** The case object each cType names (CASE_OBJECTS_ACCESS_SQL kind), and the route's refusal text for it. */
const SHARED_USERS_KIND = Object.freeze({ D: 'docLink', F: 'fact', W: 'webLink' } as const satisfies Record<string, CaseObjectKind>);
const SHARED_USERS_REFUSED = Object.freeze({ D: SHARED_USERS_DOCLINK_REFUSED, F: SHARED_USERS_FACT_REFUSED, W: SHARED_USERS_WEBLINK_REFUSED });

/**
 * Task 20: the read gate of GET /navigation/sharedusers. public.et_navigate_shared_users answers who a DocLink ('D',
 * DMShared), a fact ('F', FMShared) or a web link ('W', WMShared) is shared with, by nId alone, in any case.
 *  1. 'D' and 'F' first take the rule of the neighbour that already reads the object:
 *     - 'D': the DocLink view rule (libs/permissions doclink.ts DOCLINK_VIEW_SQL, through doclink-access.ts
 *       viewableDocLinkIds): the owner or a DMShared recipient, no platform-admin bypass;
 *     - 'F': the fact view rule (et_fact_permissions.bCanView, fact-access.ts assertCanViewFact, as fact/comments/add).
 *  2. Every type: the object's case, resolved on the server (CASE_OBJECTS_ACCESS_SQL.docLink / fact / webLink):
 *     a platform admin, or an active member of it (TeamRelation cStatus 'A'), then the access limit of that case
 *     (assertCanReadCaseObjects, case-object-change-gate.ts, the helper 'W' always used). Task 20 fix round 1 (review
 *     I1; owner 2026-12-05 "No, team only": a DocLink or a fact is never shared outside the case's team) added this
 *     step to 'D' and 'F', which until then ran the access limit alone (assertCaseObjectsWithinLimit), so a recipient
 *     who had left the team or whose row was switched off still read the share list.
 *  3. 'F' only, when step 2 refused for want of an admin flag or an active team row (Task 20 fix round 2, concern B1;
 *     owner 2026-12-05 "Yes, own FACTs"): the FACT's OWNER who is assigned to a session of the FACT's case is served
 *     after all (assertOwnFactBySessionAssignment below). Step 2's other answers (the ended 403, a 500) stand.
 * `nMasterid` must be the token user (JwtMiddleware stamps it). 400 for a missing id or another type, before any
 * look-up; 403 `{msg: -1, value}` for a refusal; 500 with fixed text when a look-up fails. Throws before the SP.
 */
export async function assertCanReadSharedUsers(
  db: Pick<DbService, 'rowQuery' | 'executeRef'>,
  gate: Pick<CaseAccessGateService, 'check'>,
  nMasterid: unknown,
  cType: unknown,
  nId: unknown,
): Promise<void> {
  if (!isObjectId(nId) || (cType !== 'D' && cType !== 'F' && cType !== 'W')) {
    throw new BadRequestException({ msg: -1, value: SHARED_USERS_REQUIRED });
  }
  const id = nId.toLowerCase();
  const refused = SHARED_USERS_REFUSED[cType];
  if (cType !== 'W') {
    if (!isObjectId(nMasterid)) throw new ForbiddenException({ msg: -1, value: refused });
    if (cType === 'D') {
      const visible = await viewableDocLinkIds(db, nMasterid, [id]);
      if (visible === null) throw new InternalServerErrorException({ msg: -1, value: DOCLINK_VIEW_CHECK_FAILED });
      if (!visible.includes(id)) throw new ForbiddenException({ msg: -1, value: refused });
    } else {
      await assertCanViewFact(db, nMasterid, id);
    }
  }
  try {
    await assertCanReadCaseObjects(gate, db, nMasterid, [{ kind: SHARED_USERS_KIND[cType], ids: [id] }], refused);
  } catch (error) {
    if (cType !== 'F' || !isObjectId(nMasterid) || !isCaseObjectRefusal(error, refused)) throw error;
    await assertOwnFactBySessionAssignment(db, gate, nMasterid, id, refused);
  }
}

