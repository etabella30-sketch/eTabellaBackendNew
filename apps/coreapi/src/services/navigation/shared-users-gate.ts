import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanReadCaseObjects, assertCaseObjectsWithinLimit, CaseAccessGateService } from '@app/global/case-access';
import { DOCLINK_VIEW_CHECK_FAILED, isObjectId } from '@app/permissions';
import { viewableDocLinkIds } from '../doclink/doclink-access';
import { assertCanViewFact } from '../fact/fact-access';

export const SHARED_USERS_REQUIRED = 'An id and a type (D, F or W) are required';
export const SHARED_USERS_DOCLINK_REFUSED = 'You are not permitted to read this DocLink';
export const SHARED_USERS_WEBLINK_REFUSED = 'You are not permitted to read this web link';

/**
 * Task 20: the read gate of GET /navigation/sharedusers. public.et_navigate_shared_users answers who a DocLink ('D',
 * DMShared), a fact ('F', FMShared) or a web link ('W', WMShared) is shared with, by nId alone, in any case. Each type
 * takes the rule of the neighbour that already reads that object, then the access limit of the object's case:
 *  - 'D': the DocLink view rule (libs/permissions doclink.ts DOCLINK_VIEW_SQL, through doclink-access.ts
 *    viewableDocLinkIds, which doclink/docdetail runs): the owner or a DMShared recipient, no platform-admin bypass;
 *  - 'F': the fact view rule (et_fact_permissions.bCanView, fact-access.ts assertCanViewFact, as fact/comments/add);
 *  - 'W': the web link's case (CASE_OBJECTS_ACCESS_SQL.webLink): a platform admin or an active member of it.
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
  if (cType === 'W') {
    await assertCanReadCaseObjects(gate, db, nMasterid, [{ kind: 'webLink', ids: [id] }], SHARED_USERS_WEBLINK_REFUSED);
    return;
  }
  if (!isObjectId(nMasterid)) {
    throw new ForbiddenException({ msg: -1, value: cType === 'D' ? SHARED_USERS_DOCLINK_REFUSED : 'You are not permitted to view this fact' });
  }
  if (cType === 'D') {
    const visible = await viewableDocLinkIds(db, nMasterid, [id]);
    if (visible === null) throw new InternalServerErrorException({ msg: -1, value: DOCLINK_VIEW_CHECK_FAILED });
    if (!visible.includes(id)) throw new ForbiddenException({ msg: -1, value: SHARED_USERS_DOCLINK_REFUSED });
    await assertCaseObjectsWithinLimit(gate, db, 'docLink', nMasterid, [id]);
    return;
  }
  await assertCanViewFact(db, nMasterid, id);
  await assertCaseObjectsWithinLimit(gate, db, 'fact', nMasterid, [id]);
}
