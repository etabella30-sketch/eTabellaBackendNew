import { BadRequestException, ForbiddenException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCaseAccessLimit, CaseAccessGateService } from '@app/global/case-access';
import { isObjectId } from '@app/permissions';
import { assertCanCreateFact } from '../fact/fact-access';

/**
 * Create gate for weblink/insertweb, run before public.et_web_insert. The SP stores the web link (WebMaster,
 * WebDetail, Annotations) on the document nBDid under that document's case (SectionMaster through
 * BundleDetail.nSectionid), shares it with the jUsers given and answers the notifications to send; it checked no
 * one. The rule is the one for adding a mark to a document, the fact create rule (assertCanCreateFact,
 * FACT_CREATE_TARGET_SQL): the document must exist in a case, and the caller (nMasterid, the token user
 * JwtMiddleware stamps) must be a platform admin or an active member of it (TeamRelation cStatus 'A'); then the
 * per-case access limit (an ended member is refused while CASE_ACCESS_ENFORCE is on).
 * 400 for a missing / malformed nBDid (no look-up), 403 `{msg: -1, value}` on any refusal, 500 when the look-up
 * fails (the fact gate's fixed text). Nothing is written or sent before it passes.
 */
export async function assertCanAddWebLink(
    db: Pick<DbService, 'rowQuery'>,
    gate: Pick<CaseAccessGateService, 'check'>,
    nMasterid: unknown,
    nBDid: unknown,
    isAdmin: boolean | undefined,
): Promise<void> {
    if (!isObjectId(nBDid)) throw new BadRequestException({ msg: -1, value: 'A document id is required' });
    const refused = new ForbiddenException({ msg: -1, value: 'You are not permitted to add web links to this case' });
    if (!isObjectId(nMasterid)) throw refused;
    let nCaseid: string;
    try {
        ({ nCaseid } = await assertCanCreateFact(db, { userId: nMasterid, isPlatformAdmin: isAdmin === true }, { nMasterid, nBDid }));
    } catch (error) {
        if (error instanceof ForbiddenException) throw refused;
        throw error; // the look-up's 500, fixed text
    }
    await assertCaseAccessLimit(gate, db, nMasterid, [{ nCaseid }], undefined, isAdmin);
}
