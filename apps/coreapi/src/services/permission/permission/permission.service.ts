import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { Injectable, Optional } from '@nestjs/common';
import { Request } from 'express';
import { KafkaGlobalService } from '@app/global/utility/kafka/kafka.shared.service';
import { announceCaseAccessChanged, CaseAccessGateService } from '@app/global/case-access';
import { isDeadlock, isRolesBusy, rolesBusy } from '../roles-busy';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { CASE_ADMINS_WITH_ROLE_SQL, caseAdminIds, caseAdminsOfCase, isSuperAdminRequest, refuseCaseAdminTargets } from '../../team/case-admin-target';
import { sameId } from '../../team/team-access';
import { assertUserOverrideTarget, assertUserPermissionTargetInCase } from '../user-override-target';
import { assertTeamInCase } from '../team-override-target';
import { caseCatalogueReq, caseRoleCoverageReq, caseRoleDetailReq, caseRoleDetailRes, caseRoleResetReq, caseRoleResetRes, caseRoleSaveReq, caseRoleSaveRes, catalogueReq, catalogueRow, enforcementListReq, enforcementRow, enforcementSetReq, enforcementSetRes, globalRoleApplyCheckedReq, globalRoleApplyReq, globalRoleApplyRes, globalRoleBuilderReq, globalRoleBuilderRes, globalRoleCoverageReq, globalRoleCoverageRow, globalRoleDetailReq, globalRoleDetailRes, globalRoleListReq, globalRoleRefusal, globalRoleRow, globalRoleSaveReq, globalRoleSaveRes, globalRoleTemplateReq, globalRoleTemplateRes, globalUserRoleSetReq, globalUserRoleSetRes, globalUserRolesReq, globalUserRolesRes, roleBuilderReq, roleBuilderRes, roleModuleReq, roleModuleRes, roleModuleResetReq, roleModuleUpdateReq, roleModuleUpdateRes, rolePermissionReq, roleStatusReq, roleStatusRes, teamCatalogueOverrideReq, teamCatalogueOverrideRes, teamCatalogueReq, teamCatalogueRow, teamModuleReq, teamOverrideReq, teamOverrideRes, userCatalogueOverrideReq, userCatalogueOverrideRes, userCatalogueReq, userCatalogueRow, userModuleReq, userOverrideReq, userOverrideRes, userPermissionListReq, userPermissionReq, userQuotaReq, userQuotaRes, userStatusReq, userStatusRes, myAdminReq, myAdminRes, myCatalogueReq, myCatalogueRes } from 'apps/coreapi/src/interfaces/permissions.interface';

/** Global roles: what the client gets when the database call fails. Never the database's own text. */
const GLOBAL_FAILED: globalRoleRefusal = { msg: -1, value: 'Failed' };

/** A failed global roles call: "try again" when the global roles key was busy (55P03), otherwise GLOBAL_FAILED. */
const globalFailure = (error: unknown): globalRoleRefusal => (isRolesBusy(error) ? rolesBusy() : { ...GLOBAL_FAILED });

/** The catalogue for the role pages of a case: the columns of et_pm_catalogue (migration 2026-12-10e), in its order. */
export const CASE_CATALOGUE_SQL = 'SELECT c."cKey", c."cHeading", c."cGroup", c."cLabel", c."bSensitive", c."nOrder", c."nPMid", '
    + 'c."cShowHeading", c."cShowGroup", c."nShowOrder", c."bShowGlobal", c."bShowCase", c."cCaseLabel" '
    + 'FROM public."PermissionCatalogue" c ORDER BY c."nOrder"';

/**
 * nVersion is a bigint: node-pg hands it over as text and it goes to the client as that text. Should a driver ever
 * give a number, it is turned into its digits (never the other way round: a bigint past 2^53 would lose digits).
 */
const versionAsText = (row: globalRoleApplyRes): globalRoleApplyRes =>
    (typeof row?.nVersion === 'number' || typeof row?.nVersion === 'bigint' ? { ...row, nVersion: String(row.nVersion) } : row);

/** N3: has the caller an ACTIVE team row in the case? ($1 case, $2 verified caller). */
export const PERMISSIONLIST_ACTIVE_ROW_SQL = `SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2 AND t."cStatus" = 'A' LIMIT 1`;

/** permission/resetpermission of one person when the legacy reset ran but the reset of the new permissions did not (a retry is safe). */
export const CATALOGUE_RESET_FAILED = 'The role was reset, but the newer permissions could not be reset. Try again.';

/** A database without 2026-12-10f: the function is missing (SQLSTATE 42883, or DbService's message only). */
const isMissingFunction = (error: unknown, name: string): boolean => {
    if (error && typeof error === 'object' && (error as { code?: unknown }).code === '42883') return true;
    const text = typeof error === 'string' ? error : String((error as { message?: unknown } | null)?.message ?? '');
    return text.includes(name) && text.includes('does not exist');
};

/** The rows of a SETOF refcursor read, or its one refusal row as an object. */
const rowsOrRefusal = <T>(rows: unknown): T[] | { msg: number; value: string } => {
    const list = Array.isArray(rows) ? rows : [];
    const first = list[0] as { msg?: unknown; value?: unknown } | undefined;
    if (list.length === 1 && first?.msg === -1) return { msg: -1, value: String(first.value ?? 'Failed to fetch') };
    return list as T[];
};

@Injectable()
export class PermissionService {

    /**
     * kafka (Task 24): CASE-ACCESS-CHANGED after a status change, so open live rooms are re-checked at once.
     * gate (Task 30 R1): this process forgets its cached case-access answers for the changed case at once (an inactive
     * team row is no access); other processes follow within the gate's pass TTL.
     */
    constructor(private db: DbService, public rds: RedisDbService, @Optional() private readonly kafka?: KafkaGlobalService,
        @Optional() private readonly gate?: CaseAccessGateService) {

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


    async updateStatus(body: roleStatusReq, req?: Request): Promise<roleStatusRes> {
        // Task 27 I2: a status other than 'A' deactivates every holder of the role in the case; only a super admin may
        // deactivate another Case Admin that way (a missing request is not a super admin).
        if (!isSuperAdminRequest(req) && body.cStatus !== 'A') {
            refuseCaseAdminTargets(await caseAdminIds(this.db, CASE_ADMINS_WITH_ROLE_SQL, [body.nCaseid, CASE_ADMIN_ROLE_ID, body.nRoleid]), body.nMasterid);
        }
        let res = await this.db.executeRef('pm_role_statusmanage', body);
        if (res.success) {
            if (typeof body.nCaseid === 'string') this.gate?.forgetCase(body.nCaseid);
            void announceCaseAccessChanged(this.kafka, body.nCaseid, []);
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

    /**
     * One permission of one person in one case: 'role' (follow the role again), 'allow' or 'deny'. The target rule runs
     * first; et_pm_user_override_set checks the caller and the target again and answers its own refusal row.
     */
    async setUserOverride(body: userOverrideReq, req?: Request): Promise<userOverrideRes> {
        await assertUserOverrideTarget(this.db, req, body.nCaseid, body.nUserid, body.nMasterid);
        const res = await this.db.executeRef('pm_user_override_set', body);
        if (res.success) {
            return res.data[0][0];
        }
        if (isRolesBusy(res.error)) {
            return rolesBusy() as userOverrideRes;
        }
        return { msg: -1, value: 'updation failed' };
    }

    /**
     * One permission of one team in one case: 'role' (follow the team's role again), 'allow' or 'deny'. The team must
     * belong to the case (403 before the procedure); et_pm_team_override_set checks it again and answers its own refusal row.
     */
    async setTeamOverride(body: teamOverrideReq): Promise<teamOverrideRes> {
        await assertTeamInCase(this.db, body.nCaseid, body.nTeamid);
        const res = await this.db.executeRef('pm_team_override_set', body);
        if (res.success) {
            return res.data[0][0];
        }
        if (isRolesBusy(res.error)) {
            return rolesBusy() as teamOverrideRes;
        }
        return { msg: -1, value: 'updation failed' };
    }

    /** The permissions of a team (or, with no team yet, of a role); a named team must belong to the case. */
    async getTeamModules(query: teamModuleReq): Promise<any> {
        if (query.nTeamid) {
            await assertTeamInCase(this.db, query.nCaseid, query.nTeamid);
        }
        const res = await this.db.executeRef('pm_team_modules', query);
        if (res.success) {
            return res.data[0];
        }
        return { msg: -1, value: 'Failed to fetch' };
    }

    // ---- Person and team changes of the new permissions (2026-12-10f) -------------------------------------------------
    // The same target rules as permission/useroverride and permission/teamoverride; each et_pm_*_catalogue* function
    // checks the caller (et_case_role_allowed) and the target again and answers its own refusal row.

    // ---- The caller's own admin scope (2026-12-11a) --------------------------------------------------------------------
    // Both read the token user only (JwtMiddleware writes nMasterid over the client's); the functions decide super admin
    // from "UserMaster"."isAdmin" themselves. A failure answers without database text.

    /** The cases the caller administers (active Case Admin, View case on, not archived, access not ended). */
    async getMyAdmin(query: myAdminReq): Promise<myAdminRes> {
        const res = await this.db.executeRef('pm_my_admin', { nMasterid: query?.nMasterid });
        const row = res.success ? res.data?.[0]?.[0] : undefined;
        return row ?? { msg: -1, value: 'Failed to fetch' };
    }

    /** The permission keys on for the caller in one case, in the catalogue's order; a refusal row as it comes. */
    async getMyCatalogue(query: myCatalogueReq): Promise<myCatalogueRes> {
        const res = await this.db.executeRef('pm_my_catalogue', { nCaseid: query?.nCaseid, nMasterid: query?.nMasterid });
        const row = res.success ? res.data?.[0]?.[0] : undefined;
        return row ?? { msg: -1, value: 'Failed to fetch' };
    }

    /** The new permissions of one person in one case: role value, team verdict, own change, value now. */
    async getUserCatalogue(query: userCatalogueReq): Promise<userCatalogueRow[] | { msg: number; value: string }> {
        const res = await this.db.executeRef('pm_user_catalogue', query);
        if (res.success) {
            return rowsOrRefusal<userCatalogueRow>(res.data[0]);
        }
        return { msg: -1, value: 'Failed to fetch' };
    }

    /** One new permission of one person in one case: never the caller's own; a Case Admin's only by a super admin. */
    async setUserCatalogueOverride(body: userCatalogueOverrideReq, req?: Request): Promise<userCatalogueOverrideRes> {
        await assertUserOverrideTarget(this.db, req, body.nCaseid, body.nUserid, body.nMasterid);
        const res = await this.db.executeRef('pm_user_catalogue_set', body);
        if (res.success) {
            return res.data[0][0];
        }
        if (isRolesBusy(res.error)) {
            return rolesBusy() as userCatalogueOverrideRes;
        }
        return { msg: -1, value: 'updation failed' };
    }

    /** The new permissions of a team (or, with no team yet, of a role); a named team must belong to the case. */
    async getTeamCatalogue(query: teamCatalogueReq): Promise<teamCatalogueRow[] | { msg: number; value: string }> {
        if (query.nTeamid) {
            await assertTeamInCase(this.db, query.nCaseid, query.nTeamid);
        }
        const res = await this.db.executeRef('pm_team_catalogue', query);
        if (res.success) {
            return rowsOrRefusal<teamCatalogueRow>(res.data[0]);
        }
        return { msg: -1, value: 'Failed to fetch' };
    }

    /** One new permission of one team in one case; the team must belong to the case (403 before the procedure). */
    async setTeamCatalogueOverride(body: teamCatalogueOverrideReq): Promise<teamCatalogueOverrideRes> {
        await assertTeamInCase(this.db, body.nCaseid, body.nTeamid);
        const res = await this.db.executeRef('pm_team_catalogue_set', body);
        if (res.success) {
            return res.data[0][0];
        }
        if (isRolesBusy(res.error)) {
            return rolesBusy() as teamCatalogueOverrideRes;
        }
        return { msg: -1, value: 'updation failed' };
    }

    async updateModule(body: roleModuleUpdateReq, req?: Request): Promise<roleModuleUpdateRes> {
        // A change for one person (not a role): never the caller's own, a Case Admin's only by a super admin.
        // (With a role named the procedure takes its role branch and ignores the person.)
        await this.assertPersonTarget(body, req);
        let res = await this.db.executeRef('pm_update_modules', body);
        if (res.success) {
            return res.data[0][0];
        } else if (isRolesBusy(res.error)) {
            // Migration D: a role-level toggle seeds the case first; a global role change holding the global roles key
            // makes the seed raise 55P03. The page gets "try again", never the database text.
            return rolesBusy();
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

    async updateUserStatus(body: userStatusReq, req?: Request): Promise<userStatusRes> {
        // Task 27 I2: only a super admin may deactivate another Case Admin (a missing request is not a super admin).
        if (!isSuperAdminRequest(req) && body.cStatus !== 'A') {
            const admins = await caseAdminsOfCase(this.db, body.nCaseid);
            refuseCaseAdminTargets(admins && admins.filter((id) => sameId(id, body.nUserid)), body.nMasterid);
        }
        let res = await this.db.executeRef('pm_user_statusmanage', body);
        if (res.success) {
            if (typeof body.nCaseid === 'string' && typeof body.nUserid === 'string') this.gate?.forget(body.nUserid, body.nCaseid);
            void announceCaseAccessChanged(this.kafka, body.nCaseid, [body.nUserid]);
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


    /**
     * Task 30 fix round 2 (N3, ruling option a): permission/permissionlist is on the assignment allow-list. A caller with
     * no ACTIVE team row in the case (inactive = removed) and not a platform admin gets exactly what a removed person
     * gets: the same answer with jPermission null (a removed person has no UserPermission rows). A failed look-up
     * answers the same (fails closed). Members and platform admins are unchanged.
     */
    async getUserpermissionListAsCaller(query: userPermissionListReq, userId: string | undefined, isAdmin: boolean): Promise<any> {
        const out = await this.getUserpermissionList(query);
        if (isAdmin || !out || typeof out !== 'object' || out.msg !== 1) return out;
        let active = false;
        try {
            const r = await this.db.rowQuery(PERMISSIONLIST_ACTIVE_ROW_SQL, [query?.nCaseid, userId]);
            active = !!(r?.success && Array.isArray(r.data) && r.data.length > 0);
        } catch {
            active = false;
        }
        return active ? out : { ...out, jPermission: null };
    }

    async getUserpermissionList(query: userPermissionListReq): Promise<any> {
        let res = await this.db.executeRef('pm_get_user_permission', query);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }
    
    async resetPermission(body: roleModuleResetReq, req?: Request): Promise<roleModuleUpdateRes> {
        await this.assertPersonTarget(body, req);
        const res = await this.runResetPermission(body);
        // Owner decision D2 (2026-12-10f): a person's reset to the role clears their changes of the new permissions too.
        if (body.nUserid && !body.nRoleid && Number(res?.msg) === 1) {
            return await this.resetUserCatalogue(body, res);
        }
        return res;
    }

    /**
     * After the legacy reset of one person: et_pm_user_catalogue_reset (2026-12-10f). A database without that migration
     * keeps the legacy answer; any other failure or refusal says so (the legacy part is done; running both again is safe).
     */
    private async resetUserCatalogue(body: roleModuleResetReq, legacy: roleModuleUpdateRes): Promise<roleModuleUpdateRes> {
        const res = await this.db.executeRef('pm_user_catalogue_reset', { nCaseid: body.nCaseid, nUserid: body.nUserid, nMasterid: body.nMasterid });
        if (res.success && Number(res.data?.[0]?.[0]?.msg) === 1) {
            return legacy;
        }
        if (!res.success && isMissingFunction(res.error, 'et_pm_user_catalogue_reset')) {
            return legacy;
        }
        return { msg: -1, value: CATALOGUE_RESET_FAILED };
    }

    private async assertPersonTarget(body: { nCaseid: string; nRoleid?: string; nUserid?: string; nMasterid?: string }, req?: Request): Promise<void> {
        if (!body.nUserid || body.nRoleid) return;
        await assertUserOverrideTarget(this.db, req, body.nCaseid, body.nUserid, body.nMasterid);
        await assertUserPermissionTargetInCase(this.db, body.nCaseid, body.nUserid);
    }

    private async runResetPermission(body: roleModuleResetReq): Promise<roleModuleUpdateRes> {
        let res = await this.db.executeRef('pm_reset_permission', body);
        if (res.success) {
            // Migration D: a busy global roles key comes back as the row { msg -1, value 'Roles are being updated, ...' }.
            return res.data[0][0];
        } else if (isRolesBusy(res.error)) {
            return rolesBusy();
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
        if (isRolesBusy(res.error)) {
            return rolesBusy();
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
            return globalFailure(res.error);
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

    /**
     * What applying a role's template to every case would change (et_global_role_apply_preview; writes nothing): the
     * counts, nSkipped, nVersion and jDenied the apply must be given back.
     */
    async previewGlobalRoleApply(query: globalRoleApplyReq): Promise<globalRoleApplyRes> {
        const { nRoleid, nMasterid } = query;
        return versionAsText(await this.globalRow<globalRoleApplyRes>('global_role_apply_preview', { nRoleid, nMasterid }));
    }

    /**
     * Applies a role's template to every case and its holders (et_global_role_apply), checked against the preview the
     * page showed: 'Changed since preview' comes back with the fresh values and nothing written.
     */
    async applyGlobalRole(body: globalRoleApplyCheckedReq): Promise<globalRoleApplyRes> {
        const { nRoleid, nVersion, nCases, nPeople, nPeopleDisabled, nMasterid } = body;
        return versionAsText(await this.globalRow<globalRoleApplyRes>('global_role_apply',
            { nRoleid, nVersion, nCases, nPeople, nPeopleDisabled, nMasterid }));
    }

    /** The permission catalogue by nOrder (et_pm_catalogue). A refusal comes back as { msg -1, value }, not as a list. */
    async getCatalogue(query: catalogueReq): Promise<catalogueRow[] | globalRoleRefusal> {
        return this.globalRows<catalogueRow>('pm_catalogue', { nMasterid: query.nMasterid });
    }

    /** One role's details and the permissions it has on (et_global_role_detail, read only). */
    async getGlobalRoleDetail(query: globalRoleDetailReq): Promise<globalRoleDetailRes> {
        const { nRoleid, nMasterid } = query;
        return this.globalRow('global_role_detail', { nRoleid, nMasterid });
    }

    /** How many permissions of each heading each role has on (et_global_role_coverage, read only). */
    async getGlobalRoleCoverage(query: globalRoleCoverageReq): Promise<globalRoleCoverageRow[] | globalRoleRefusal> {
        return this.globalRows<globalRoleCoverageRow>('global_role_coverage', { nMasterid: query.nMasterid });
    }

    /**
     * Creates or edits a global role with its permissions (et_global_role_save). nBasedOnRoleid is sent as given (null =
     * Blank); an edit sends the cVersion it was opened with and gets 'Changed since you opened it' if the role moved.
     */
    async saveGlobalRole(body: globalRoleSaveReq): Promise<globalRoleSaveRes> {
        const { nRoleid, cRole, nBasedOnRoleid, jOn, cPurpose, cAppliesTo, cVersion, nMasterid } = body;
        // QueryBuilder turns every c key that is missing or null into '' (and the function would read '' as a value), so
        // a key without a value is left out altogether: the function then sees it as missing. nBasedOnRoleid keeps null
        // (= Blank) when the client sent null and stays absent when it did not (JSON drops undefined).
        const params: Record<string, unknown> = {};
        const put = (key: string, value: string | null | undefined) => { if (value !== undefined && value !== null && value !== '') params[key] = value; };
        put('nRoleid', nRoleid);
        put('cRole', cRole);
        if (nBasedOnRoleid !== undefined) params.nBasedOnRoleid = nBasedOnRoleid;
        params.jOn = jOn;
        put('cPurpose', cPurpose);
        put('cAppliesTo', cAppliesTo);
        put('cVersion', cVersion);
        params.nMasterid = nMasterid;
        return this.globalRow('global_role_save', params);
    }

    /**
     * One role valid in one case and the permissions it has on there (et_case_role_detail, read only). The route is
     * behind CaseAdminMiddleware on nCaseid; the function checks the same rule again.
     */
    async getCaseRoleDetail(query: caseRoleDetailReq): Promise<caseRoleDetailRes> {
        const { nCaseid, nRoleid, nMasterid } = query;
        return this.globalRow('case_role_detail', { nCaseid, nRoleid, nMasterid });
    }

    /** How many permissions of each heading each role valid in a case has on there (et_case_role_coverage, read only). */
    /**
     * The permission catalogue for the role pages of a case (Roles and access card, 2026-12-11): the columns
     * et_pm_catalogue returns, read from the table (no case data in it; that function stays a super admin's). Who may
     * read it is checked before (case admin of nCaseid with View case); a failure is Failed, never the database text.
     */
    async getCaseCatalogue(_query: caseCatalogueReq): Promise<catalogueRow[] | globalRoleRefusal> {
        try {
            const res: any = await this.db.rowQuery(CASE_CATALOGUE_SQL, []);
            return res?.success && Array.isArray(res.data) ? res.data : { ...GLOBAL_FAILED };
        } catch {
            return { ...GLOBAL_FAILED };
        }
    }

    async getCaseRoleCoverage(query: caseRoleCoverageReq): Promise<globalRoleCoverageRow[] | globalRoleRefusal> {
        const { nCaseid, nMasterid } = query;
        return this.globalRows<globalRoleCoverageRow>('case_role_coverage', { nCaseid, nMasterid });
    }

    /**
     * Creates a role of a case, or edits a role in a case, with its permissions (et_case_role_save, one transaction).
     * Keys are sent as saveGlobalRole sends them: a c key or nRoleid without a value is left out (QueryBuilder would make
     * a present one ''), nBasedOnRoleid keeps null (= Blank). The save takes the case's role locks, so a deadlock with
     * another writer of the same case is answered as busy (PostgreSQL rolled this side back; never retried here).
     */
    async saveCaseRole(body: caseRoleSaveReq): Promise<caseRoleSaveRes> {
        const { nCaseid, nRoleid, cRole, nBasedOnRoleid, jOn, cPurpose, cAppliesTo, cVersion, nMasterid } = body;
        const params: Record<string, unknown> = { nCaseid };
        const put = (key: string, value: string | null | undefined) => { if (value !== undefined && value !== null && value !== '') params[key] = value; };
        put('nRoleid', nRoleid);
        put('cRole', cRole);
        if (nBasedOnRoleid !== undefined) params.nBasedOnRoleid = nBasedOnRoleid;
        params.jOn = jOn;
        put('cPurpose', cPurpose);
        put('cAppliesTo', cAppliesTo);
        put('cVersion', cVersion);
        params.nMasterid = nMasterid;
        return this.globalRow('case_role_save', params, true);
    }

    /**
     * "Reset to default" of one role in one case, all 185 permissions (et_case_role_reset, 2026-12-10b, one transaction):
     * exactly nCaseid, nRoleid and the signed-in user. It takes the case's role locks as saveCaseRole does, so a deadlock
     * with another writer of the same case is answered as busy (PostgreSQL rolled this side back; never retried here).
     */
    async resetCaseRole(body: caseRoleResetReq): Promise<caseRoleResetRes> {
        const { nCaseid, nRoleid, nMasterid } = body;
        return this.globalRow('case_role_reset', { nCaseid, nRoleid, nMasterid }, true);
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
        // Migration E review E1: this change can deadlock with B's team setup (et_user_team_management) on the same
        // person in the same case; PostgreSQL rolls the aborted side back and the page is told to try again (no retry).
        return this.globalRow('global_userrole_set', { nUserid, nCaseid, nRoleid, nMasterid }, true);
    }

    /** The rows of an et_* read function; a refusal row (msg < 0) answers as { msg -1, value }, a failure as GLOBAL_FAILED. */
    private async globalRows<T>(fn: string, params: object): Promise<T[] | globalRoleRefusal> {
        const res = await this.db.executeRef(fn, params);
        if (!res.success) {
            return globalFailure(res.error);
        }
        const rows = res.data?.[0] ?? [];
        const first = rows[0];
        if (first && Number(first.msg) < 0) {
            return { msg: -1, value: first.value };
        }
        return rows;
    }

    /**
     * The one row of an et_global_* function (a refusal row, the busy one included, as it came); a failure is the busy
     * answer when the global roles key was busy (55P03) or, where the caller says so, on a deadlock (40P01); otherwise
     * GLOBAL_FAILED.
     */
    private async globalRow<T>(fn: string, params: object, deadlockIsBusy = false): Promise<T> {
        const res = await this.db.executeRef(fn, params);
        if (res.success) {
            return res.data?.[0]?.[0] ?? { ...GLOBAL_FAILED };
        }
        if (deadlockIsBusy && isDeadlock(res.error)) {
            return rolesBusy() as T;
        }
        return globalFailure(res.error) as T;
    }

}
