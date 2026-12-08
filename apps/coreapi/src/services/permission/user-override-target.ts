import { ForbiddenException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { CASE_ADMIN_TARGET_REFUSAL, caseAdminsOfCase, isSuperAdminRequest } from '../team/case-admin-target';
import { sameId } from '../team/team-access';

export const OWN_PERMISSIONS_REFUSAL = 'You cannot change your own permissions';

/**
 * The target rule of every per-person permission write (permission/useroverride, and updatemodule / resetpermission
 * when they name a person), in one place. Runs before any procedure; the route is already behind CaseAdminMiddleware
 * (the caller is a Case Admin of the case, or a super admin).
 *  - 403 OWN_PERMISSIONS_REFUSAL: the target is the caller, or the caller is unknown. No one changes their own.
 *  - 403 CASE_ADMIN_TARGET_REFUSAL: the target is a Case Admin of the case and the caller is not a super admin; also
 *    when the look-up fails (fail closed).
 * A super admin target is refused by the procedure itself ('Not allowed'), as is a person who is not in the case.
 */
export async function assertUserOverrideTarget(db: DbService, req: unknown, nCaseid: string, nUserid: string, callerId: string | undefined): Promise<void> {
    if (!callerId || sameId(nUserid, callerId)) {
        throw new ForbiddenException({ msg: -1, value: OWN_PERMISSIONS_REFUSAL });
    }
    if (isSuperAdminRequest(req)) return;
    const admins = await caseAdminsOfCase(db, nCaseid);
    if (admins === null || admins.some((id) => sameId(id, nUserid))) {
        throw new ForbiddenException({ msg: -1, value: CASE_ADMIN_TARGET_REFUSAL });
    }
}
