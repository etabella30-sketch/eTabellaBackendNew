import { ForbiddenException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { CASE_ADMIN_TARGET_REFUSAL, caseAdminsOfCase, isSuperAdminRequest } from '../team/case-admin-target';
import { sameId } from '../team/team-access';

export const OWN_PERMISSIONS_REFUSAL = 'You cannot change your own permissions';

/**
 * The target rule of a write that names ONE PERSON (permission/useroverride, and updatemodule / resetpermission when
 * they name a person and no role). Runs before any procedure; the route is already behind CaseAdminMiddleware (the
 * caller is a Case Admin of the case, or a super admin).
 *  - 403 OWN_PERMISSIONS_REFUSAL: the target is the caller, or the caller is unknown. No one changes their own.
 *  - 403 CASE_ADMIN_TARGET_REFUSAL: the target is a Case Admin of the case and the caller is not a super admin; also
 *    when the look-up fails (fail closed).
 * Not covered here: a ROLE-level change (nRoleid) reaches every holder of that role, the caller and Case Admins
 * included; that is the older behaviour of the Roles tab and is unchanged.
 * et_pm_user_override_set itself refuses a super admin target ('Not allowed') and a person who is not in the case;
 * the two older procedures do not, so their callers also run assertUserPermissionTargetInCase.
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

/** $1 case, $2 person: is the person an active super admin, and do they have a row in the case (any status)? */
export const USER_PERMISSION_TARGET_SQL =
    `SELECT EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $2::uuid AND u."isAdmin" = true) AS "bAdmin", ` +
    `EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = $1::uuid AND tr."nUserid" = $2::uuid) AS "bMember"`;

/**
 * For updatemodule / resetpermission when they name a person: et_pm_update_modules and et_pm_reset_permission check
 * neither the caller nor the target, so a row could be written for a super admin or for someone outside the case.
 * 403 'Not allowed' for a super admin target, 403 'User not in case' for anyone without a row in the case, for every
 * caller; 403 when the look-up fails (fail closed). The same answers et_pm_user_override_set gives.
 */
export async function assertUserPermissionTargetInCase(db: DbService, nCaseid: string, nUserid: string): Promise<void> {
    let row: { bAdmin?: unknown; bMember?: unknown } | undefined;
    try {
        const res: any = await db.rowQuery(USER_PERMISSION_TARGET_SQL, [nCaseid, nUserid]);
        if (!res?.success || !Array.isArray(res.data)) throw new Error('lookup failed');
        row = res.data[0];
    } catch {
        throw new ForbiddenException({ msg: -1, value: 'Not allowed' });
    }
    if (row?.bAdmin === true) throw new ForbiddenException({ msg: -1, value: 'Not allowed' });
    if (row?.bMember !== true) throw new ForbiddenException({ msg: -1, value: 'User not in case' });
}
