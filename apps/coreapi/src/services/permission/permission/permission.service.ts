import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { Injectable } from '@nestjs/common';
import { enforcementListReq, enforcementRow, enforcementSetReq, enforcementSetRes, roleBuilderReq, roleBuilderRes, roleModuleReq, roleModuleRes, roleModuleResetReq, roleModuleUpdateReq, roleModuleUpdateRes, rolePermissionReq, roleStatusReq, roleStatusRes, userModuleReq, userPermissionListReq, userPermissionReq, userQuotaReq, userQuotaRes, userStatusReq, userStatusRes } from 'apps/coreapi/src/interfaces/permissions.interface';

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

}
