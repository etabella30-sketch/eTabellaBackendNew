import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { Injectable } from '@nestjs/common';
import { enforcementListReq, enforcementRow, enforcementSetReq, enforcementSetRes, globalRoleApplyReq, globalRoleApplyRes, globalRoleBuilderReq, globalRoleBuilderRes, globalRoleListReq, globalRoleRefusal, globalRoleRow, globalRoleTemplateReq, globalRoleTemplateRes, globalUserRoleSetReq, globalUserRoleSetRes, globalUserRolesReq, globalUserRolesRes, roleBuilderReq, roleBuilderRes, roleModuleReq, roleModuleRes, roleModuleResetReq, roleModuleUpdateReq, roleModuleUpdateRes, rolePermissionReq, roleStatusReq, roleStatusRes, userModuleReq, userPermissionListReq, userPermissionReq, userQuotaReq, userQuotaRes, userStatusReq, userStatusRes } from 'apps/coreapi/src/interfaces/permissions.interface';

/** Global roles: what the client gets when the database call fails. Never the database's own text. */
const GLOBAL_FAILED: globalRoleRefusal = { msg: -1, value: 'Failed' };

@Injectable()
export class PermissionService {

    constructor(private db: DbService, public rds: RedisDbService) {

    }

    async getrolepermissionlist(query: rolePermissionReq): Promise<any> {
        query.ref = 2;
        let res = await this.db.executeRef('pm_rolepermission', query);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async updateStatus(body: roleStatusReq): Promise<roleStatusRes> {
        let res = await this.db.executeRef('pm_role_statusmanage', body);
        if (res.success) {
            try {
                // if (body.cStatus != 'A' && res.data[0][0]["users"] && res.data[0][0]["users"].length) {
                //     const keys = res.data[0][0]["users"].map(id => `user/${id}`);
                //     this.rds.deleteValue(...keys);
                // }
            } catch (error) {

            }
            return { msg: 1, value: "Updated" };
        } else {
            return { msg: -1, value: 'updation failed', error: res.error }
        }
    }

    async getRoleModules(query: roleModuleReq): Promise<roleModuleRes> {
        let res = await this.db.executeRef('pm_role_modules', query);
        if (res.success) {
            // et_pm_role_modules refuses a role that is not valid in the case (e.g. a custom role of another case) with
            // one row { msg -1, value 'Role not found' }: that is an error, not a one-module list.
            const first = res.data?.[0]?.[0];
            if (first && Number(first.msg) < 0) {
                return { msg: -1, value: 'Failed to fetch', error: first.value };
            }
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async getUserModules(query: userModuleReq): Promise<roleModuleRes> {
        let res = await this.db.executeRef('pm_user_modules', query);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async updateModule(body: roleModuleUpdateReq): Promise<roleModuleUpdateRes> {
        let res = await this.db.executeRef('pm_update_modules', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'updation failed', error: res.error }
        }
    }


    async getUserPermission(query: userPermissionReq): Promise<any> {
        query.ref = 2;
        let res = await this.db.executeRef('pm_userpermission', query);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async updateUserStatus(body: userStatusReq): Promise<userStatusRes> {
        let res = await this.db.executeRef('pm_user_statusmanage', body);
        if (res.success) {
            try {
                // if (body.cStatus != 'A') {
                //     this.rds.deleteValue(`user/${body.nUserid}`);
                // }
            } catch (error) {
            }
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'updation failed', error: res.error }
        }
    }

    async updateUserQuota(body: userQuotaReq): Promise<userQuotaRes> {
        let res = await this.db.executeRef('pm_update_quota', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'updation failed', error: res.error }
        }
    }


    async getUserpermissionList(query: userPermissionListReq): Promise<any> {
        let res = await this.db.executeRef('pm_get_user_permission', query);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }
    
    async resetPermission(body: roleModuleResetReq): Promise<roleModuleUpdateRes> {
        let res = await this.db.executeRef('pm_reset_permission', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'updation failed', error: res.error }
        }
    }

    

    async getUserCasepermission(query: userPermissionListReq): Promise<any> {
        let res = await this.db.executeRef('pm_get_case_permission', query);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    /** Create / rename / remove a custom role of a case (et_case_rolebuilder). A refusal row (msg -1) is returned as is. */
    async roleBuilder(body: roleBuilderReq): Promise<roleBuilderRes> {
        const res = await this.db.executeRef('case_rolebuilder', body);
        if (res.success) {
            return res.data?.[0]?.[0] ?? { msg: -1, value: 'Failed' };
        }
        return { msg: -1, value: 'Failed', error: res.error };
    }

    /** The release switch of every permission (et_pm_enforcement_list; the function itself refuses a non super admin). */
    async getEnforcement(query: enforcementListReq): Promise<enforcementRow[] | enforcementSetRes> {
        const res = await this.db.executeRef('pm_enforcement_list', query);
        if (res.success) {
            return res.data[0];
        }
        return { msg: -1, value: 'Failed', error: res.error };
    }

    /** Turns one permission's release switch on or off (et_pm_enforcement_set; super admin checked in SQL on nMasterid). */
    async setEnforcement(body: enforcementSetReq): Promise<enforcementSetRes> {
        const res = await this.db.executeRef('pm_enforcement_set', body);
        if (res.success) {
            return res.data?.[0]?.[0] ?? { msg: -1, value: 'Failed' };
        }
        return { msg: -1, value: 'Failed', error: res.error };
    }

    /*
     * Global roles and users with their roles (2026-12-04, owner decision D5). Super admin only: AdminMiddleware, and
     * each et_global_* function checks UserMaster.isAdmin of nMasterid again. Each method sends only the keys its
     * function reads. A database failure answers GLOBAL_FAILED (the database text stays in the server log of
     * DbService, never in the response).
     */

    /** Every role of the global page (et_global_rolelist). A refusal comes back as { msg -1, value }, not as a list. */
    async getGlobalRoles(query: globalRoleListReq): Promise<globalRoleRow[] | globalRoleRefusal> {
        const res = await this.db.executeRef('global_rolelist', { nMasterid: query.nMasterid });
        if (!res.success) {
            return { ...GLOBAL_FAILED };
        }
        const rows = res.data?.[0] ?? [];
        const first = rows[0];
        if (first && Number(first.msg) < 0) {
            return { msg: -1, value: first.value };
        }
        return rows;
    }

    /** Create / rename / remove a global custom role (et_global_rolebuilder). */
    async globalRoleBuilder(body: globalRoleBuilderReq): Promise<globalRoleBuilderRes> {
        const { permission, cRole, nRoleid, nCopyRoleid, jDenied, nMasterid } = body;
        return this.globalRow('global_rolebuilder', { permission, cRole, nRoleid, nCopyRoleid, jDenied, nMasterid });
    }

    /** A default or global role's template (et_global_role_template). Existing cases do not change. */
    async setGlobalRoleTemplate(body: globalRoleTemplateReq): Promise<globalRoleTemplateRes> {
        const { nRoleid, jDenied, nMasterid } = body;
        return this.globalRow('global_role_template', { nRoleid, jDenied, nMasterid });
    }

    /** What applying a role's template to every case would change (et_global_role_apply_preview; writes nothing). */
    async previewGlobalRoleApply(query: globalRoleApplyReq): Promise<globalRoleApplyRes> {
        const { nRoleid, nMasterid } = query;
        return this.globalRow('global_role_apply_preview', { nRoleid, nMasterid });
    }

    /** Applies a role's template to every case and its holders (et_global_role_apply). */
    async applyGlobalRole(body: globalRoleApplyReq): Promise<globalRoleApplyRes> {
        const { nRoleid, nMasterid } = body;
        return this.globalRow('global_role_apply', { nRoleid, nMasterid });
    }

    /** One page of the people in each case with their role (et_global_userroles, read only). */
    async getGlobalUserRoles(query: globalUserRolesReq): Promise<globalUserRolesRes> {
        const { cSearch, nRoleid, nCaseid, pageNumber, pageSize, nMasterid } = query;
        return this.globalRow('global_userroles', { cSearch, nRoleid, nCaseid, pageNumber, pageSize, nMasterid });
    }

    /**
     * One person's role in one case (et_global_userrole_set): the role only, never a profile field or the team. The
     * person's per-user permission exceptions in that case are reset to the new role's set.
     */
    async setGlobalUserRole(body: globalUserRoleSetReq): Promise<globalUserRoleSetRes> {
        const { nUserid, nCaseid, nRoleid, nMasterid } = body;
        return this.globalRow('global_userrole_set', { nUserid, nCaseid, nRoleid, nMasterid });
    }

    /** The one row of an et_global_* function (a refusal row as it came), or GLOBAL_FAILED. */
    private async globalRow<T>(fn: string, params: object): Promise<T> {
        const res = await this.db.executeRef(fn, params);
        if (res.success) {
            return res.data?.[0]?.[0] ?? { ...GLOBAL_FAILED };
        }
        return { ...GLOBAL_FAILED } as T;
    }

}
