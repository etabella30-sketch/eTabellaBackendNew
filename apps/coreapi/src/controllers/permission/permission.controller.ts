import { Body, Controller, Get, Post, Query, Req, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { Request } from 'express';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { PermissionService } from '../../services/permission/permission/permission.service';
import { caseCatalogueReq, caseRoleCoverageReq, caseRoleDetailReq, caseRoleDetailRes, caseRoleResetReq, caseRoleResetRes, caseRoleSaveReq, caseRoleSaveRes, catalogueReq, catalogueRow, enforcementListReq, enforcementRow, enforcementSetReq, enforcementSetRes, globalRoleApplyCheckedReq, globalRoleApplyReq, globalRoleApplyRes, globalRoleBuilderReq, globalRoleBuilderRes, globalRoleCoverageReq, globalRoleCoverageRow, globalRoleDetailReq, globalRoleDetailRes, globalRoleListReq, globalRoleRefusal, globalRoleRow, globalRoleSaveReq, globalRoleSaveRes, globalRoleTemplateReq, globalRoleTemplateRes, globalUserRoleSetReq, globalUserRoleSetRes, globalUserRolesReq, globalUserRolesRes, roleBuilderReq, roleBuilderRes, roleModuleReq, roleModuleRes, roleModuleResetReq, roleModuleUpdateReq, roleModuleUpdateRes, rolePermissionReq, roleStatusReq, roleStatusRes, teamCatalogueOverrideReq, teamCatalogueOverrideRes, teamCatalogueReq, teamCatalogueRow, teamModuleReq, teamOverrideReq, teamOverrideRes, userCatalogueOverrideReq, userCatalogueOverrideRes, userCatalogueReq, userCatalogueRow, userModuleReq, userModuleRes, userOverrideReq, userOverrideRes, userPermissionListReq, userPermissionReq, userQuotaReq, userQuotaRes, userStatusReq, userStatusRes, myAdminReq, myAdminRes, myCatalogueReq, myCatalogueRes } from '../../interfaces/permissions.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { CallerIsAdmin } from '@app/global/case-access';
import { CaseAccessAssignmentRoute } from '@app/permissions';

/** The options of main.ts's global pipe, on the case roles routes too, so their DTOs hold without it. */
const strictPipe = () => new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true });

@ApiBearerAuth('JWT')
@ApiTags('permission')
@Controller('permission')
export class PermissionController {

    constructor(private readonly permissionService: PermissionService) {
    }


    @Get('rolepermission')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getRoles(@Query() query: rolePermissionReq): Promise<any> {
        return await this.permissionService.getrolepermissionlist(query);
    }

    @Post('rolestatus')
    @UseInterceptors(LogInterceptor)
    @ApiId(56)
    async deleteCase(@Body() body: roleStatusReq, @Req() req: Request): Promise<roleStatusRes> {
        return await this.permissionService.updateStatus(body, req);
    }

    @Get('rolemodules')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getRolemoduels(@Query() query: roleModuleReq): Promise<roleModuleRes> {
        return await this.permissionService.getRoleModules(query);
    }


    @Get('usermodules')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getUsermoduels(@Query() query: userModuleReq): Promise<userModuleRes> {
        return await this.permissionService.getUserModules(query);
    }

    @Post('updatemodule')
    @UseInterceptors(LogInterceptor)
    @ApiId(55)
    async updateModule(@Body() body: roleModuleUpdateReq, @Req() req: Request): Promise<roleModuleUpdateRes> {
        return await this.permissionService.updateModule(body, req);
    }


    @Get('userpermission')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getUserpermission(@Query() query: userPermissionReq): Promise<any> {
        return await this.permissionService.getUserPermission(query);
    }

    @Post('usermanage')
    @UseInterceptors(LogInterceptor)
    @ApiId(41)
    async userStatusManage(@Body() body: userStatusReq, @Req() req: Request): Promise<userStatusRes> {
        return await this.permissionService.updateUserStatus(body, req);
    }


    @Post('updatequota')
    async updateUserQuota(@Body() body: userQuotaReq): Promise<userQuotaRes> {
        return await this.permissionService.updateUserQuota(body);
    }

    @Get('permissionlist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessAssignmentRoute('session page: a caller with no active team row gets the removed-person answer (jPermission null), never their role')
    async getUserpermissionList(@Query() query: userPermissionListReq, @Req() req: Request, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        // Task 30 fix round 2 (N3): the caller is the verified token user (etCaller), never the query.
        const userId = (req as unknown as { etCaller?: { userId?: string } })?.etCaller?.userId;
        return await this.permissionService.getUserpermissionListAsCaller(query, userId, isAdmin === true);
    }
    
    @Post('resetpermission')
    async resetPermission(@Body() body: roleModuleResetReq, @Req() req: Request): Promise<userQuotaRes> {
        return await this.permissionService.resetPermission(body, req);
    }
   
   
    @Get('casepermission')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getUserCasepermission(@Query() query: userPermissionListReq): Promise<any> {
        return await this.permissionService.getUserCasepermission(query);
    }

    // Case roles and the permission release switch (2026-12-04). GET / POST only: JwtMiddleware sets nMasterid from
    // the token for GET, POST, PUT and DELETE. No LogInterceptor: it would store the whole request body.

    /** Case admin of body.nCaseid (CaseAdminMiddleware): create / rename / remove a custom role of the case. */
    @Post('rolebuilder')
    @UsePipes(strictPipe())
    async roleBuilder(@Body() body: roleBuilderReq): Promise<roleBuilderRes> {
        return await this.permissionService.roleBuilder(body);
    }

    // The roles of one case against the catalogue (2026-12-10, case role flow): case admin of nCaseid
    // (CaseAdminMiddleware) or super admin, as rolebuilder; each et_case_role_* function checks the same rule again.

    /** Case admin of query.nCaseid: one role valid in the case, its permissions on there and the version a save sends back. */
    @Get('caserole/detail')
    @UsePipes(strictPipe())
    async getCaseRoleDetail(@Query() query: caseRoleDetailReq): Promise<caseRoleDetailRes> {
        return await this.permissionService.getCaseRoleDetail(query);
    }

    /** Case admin of query.nCaseid with View case: the permission catalogue the role pages of the case show. */
    @Get('caserole/catalogue')
    @UsePipes(strictPipe())
    async getCaseCatalogue(@Query() query: caseCatalogueReq): Promise<catalogueRow[] | globalRoleRefusal> {
        return await this.permissionService.getCaseCatalogue(query);
    }

    /** Case admin of query.nCaseid: how many permissions of each heading each role valid in the case has on there. */
    @Get('caseroles/coverage')
    @UsePipes(strictPipe())
    async getCaseRoleCoverage(@Query() query: caseRoleCoverageReq): Promise<globalRoleCoverageRow[] | globalRoleRefusal> {
        return await this.permissionService.getCaseRoleCoverage(query);
    }

    /** Case admin of body.nCaseid: create a role of the case (nRoleid null) or edit a role in the case, with its permissions. */
    @Post('caserole/save')
    @UsePipes(strictPipe())
    async saveCaseRole(@Body() body: caseRoleSaveReq): Promise<caseRoleSaveRes> {
        return await this.permissionService.saveCaseRole(body);
    }

    /**
     * Case admin of body.nCaseid (2026-12-10b): "Reset to default" of one role in the case, all 185 permissions, in one
     * transaction; logged. The old permission/resetpermission stays as it is.
     */
    @Post('caserole/reset')
    @UsePipes(strictPipe())
    async resetCaseRole(@Body() body: caseRoleResetReq): Promise<caseRoleResetRes> {
        return await this.permissionService.resetCaseRole(body);
    }

    /**
     * Case admin of body.nCaseid (CaseAdminMiddleware): one permission of one person, 'role' | 'allow' | 'deny'.
     * Never the caller's own; a Case Admin's only by a super admin (checked in the service before the procedure).
     */
    @Post('useroverride')
    @UsePipes(strictPipe())
    async setUserOverride(@Body() body: userOverrideReq, @Req() req: Request): Promise<userOverrideRes> {
        return await this.permissionService.setUserOverride(body, req);
    }

    /** Case admin of body.nCaseid (CaseAdminMiddleware): one permission of one team of that case, 'role' | 'allow' | 'deny'. */
    @Post('teamoverride')
    @UsePipes(strictPipe())
    async setTeamOverride(@Body() body: teamOverrideReq): Promise<teamOverrideRes> {
        return await this.permissionService.setTeamOverride(body);
    }

    /** Case admin of query.nCaseid (CaseAdminMiddleware): the permissions of a team of that case (or of a role, for a team not created yet). */
    @Get('teammodules')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getTeamModules(@Query() query: teamModuleReq): Promise<any> {
        return await this.permissionService.getTeamModules(query);
    }

    /**
     * Any signed-in user (excluded from CaseAdminMiddleware): the cases the CALLER administers, for the admin layout
     * (2026-12-11a). Only the token user is read: JwtMiddleware writes nMasterid over the client's.
     */
    @Get('myadmin')
    @UsePipes(strictPipe())
    async getMyAdmin(@Query() query: myAdminReq): Promise<myAdminRes> {
        return await this.permissionService.getMyAdmin(query);
    }

    /**
     * Any signed-in user (excluded from CaseAdminMiddleware): the permission keys on for the CALLER in query.nCaseid
     * (2026-12-11a). The case-access interceptor refuses a removed or ended member first; the function answers
     * 'Not in case' for anyone else who is not a super admin.
     */
    @Get('mycatalogue')
    @UsePipes(strictPipe())
    async getMyCatalogue(@Query() query: myCatalogueReq): Promise<myCatalogueRes> {
        return await this.permissionService.getMyCatalogue(query);
    }

    /** Case admin of query.nCaseid (CaseAdminMiddleware): the new permissions of one person of that case (2026-12-10f). */
    @Get('usercatalogue')
    @UsePipes(strictPipe())
    async getUserCatalogue(@Query() query: userCatalogueReq): Promise<userCatalogueRow[] | { msg: number; value: string }> {
        return await this.permissionService.getUserCatalogue(query);
    }

    /**
     * Case admin of body.nCaseid (CaseAdminMiddleware): one new permission of one person, 'role' | 'allow' | 'deny'.
     * Never the caller's own; a Case Admin's only by a super admin (checked in the service before the procedure).
     */
    @Post('usercatalogueoverride')
    @UsePipes(strictPipe())
    async setUserCatalogueOverride(@Body() body: userCatalogueOverrideReq, @Req() req: Request): Promise<userCatalogueOverrideRes> {
        return await this.permissionService.setUserCatalogueOverride(body, req);
    }

    /** Case admin of query.nCaseid (CaseAdminMiddleware): the new permissions of a team of that case (or of a role). */
    @Get('teamcatalogue')
    @UsePipes(strictPipe())
    async getTeamCatalogue(@Query() query: teamCatalogueReq): Promise<teamCatalogueRow[] | { msg: number; value: string }> {
        return await this.permissionService.getTeamCatalogue(query);
    }

    /** Case admin of body.nCaseid (CaseAdminMiddleware): one new permission of one team of that case. */
    @Post('teamcatalogueoverride')
    @UsePipes(strictPipe())
    async setTeamCatalogueOverride(@Body() body: teamCatalogueOverrideReq): Promise<teamCatalogueOverrideRes> {
        return await this.permissionService.setTeamCatalogueOverride(body);
    }

    /** Super admin only (AdminMiddleware; excluded from CaseAdminMiddleware): every permission's release switch. */
    @Get('enforcement')
    @UsePipes(strictPipe())
    async getEnforcement(@Query() query: enforcementListReq): Promise<enforcementRow[] | enforcementSetRes> {
        return await this.permissionService.getEnforcement(query);
    }

    /** Super admin only (AdminMiddleware; excluded from CaseAdminMiddleware): one permission's switch on or off. */
    @Post('enforcement')
    @UsePipes(strictPipe())
    async setEnforcement(@Body() body: enforcementSetReq): Promise<enforcementSetRes> {
        return await this.permissionService.setEnforcement(body);
    }

    // Global roles and users with their roles: the admin "Roles & permissions" page (owner decision D5, 2026-12-04).
    // Super admin only (AdminMiddleware; excluded from CaseAdminMiddleware); each et_global_* function checks again.
    // GET / POST only, no LogInterceptor (same reasons as above).

    /** Every role of the global page: the five defaults, then the active global roles. */
    @Get('globalroles')
    @UsePipes(strictPipe())
    async getGlobalRoles(@Query() query: globalRoleListReq): Promise<globalRoleRow[] | globalRoleRefusal> {
        return await this.permissionService.getGlobalRoles(query);
    }

    /** Create ('N'), rename ('E') or remove ('D') a global custom role. */
    @Post('globalrole')
    @UsePipes(strictPipe())
    async globalRoleBuilder(@Body() body: globalRoleBuilderReq): Promise<globalRoleBuilderRes> {
        return await this.permissionService.globalRoleBuilder(body);
    }

    /** A default or global role's template (the denied modules). Existing cases do not change. */
    @Post('globalrole/template')
    @UsePipes(strictPipe())
    async setGlobalRoleTemplate(@Body() body: globalRoleTemplateReq): Promise<globalRoleTemplateRes> {
        return await this.permissionService.setGlobalRoleTemplate(body);
    }

    /** What applying a role's template to every case would change. Writes nothing. */
    @Get('globalrole/apply-preview')
    @UsePipes(strictPipe())
    async previewGlobalRoleApply(@Query() query: globalRoleApplyReq): Promise<globalRoleApplyRes> {
        return await this.permissionService.previewGlobalRoleApply(query);
    }

    /**
     * Applies a role's template to every case and the people holding the role there, checked against the preview the
     * page showed (nVersion and the counts): 'Changed since preview' comes back with the fresh values.
     */
    @Post('globalrole/apply')
    @UsePipes(strictPipe())
    async applyGlobalRole(@Body() body: globalRoleApplyCheckedReq): Promise<globalRoleApplyRes> {
        return await this.permissionService.applyGlobalRole(body);
    }

    // The role catalogue and the role save (2026-12-09): super admin only, as the routes above (permission.module.ts).

    /** The permission catalogue (185 permissions in their order). */
    @Get('catalogue')
    @UsePipes(strictPipe())
    async getCatalogue(@Query() query: catalogueReq): Promise<catalogueRow[] | globalRoleRefusal> {
        return await this.permissionService.getCatalogue(query);
    }

    /** One role's details and the permissions it has on, with the version an edit must send back. */
    @Get('globalrole/detail')
    @UsePipes(strictPipe())
    async getGlobalRoleDetail(@Query() query: globalRoleDetailReq): Promise<globalRoleDetailRes> {
        return await this.permissionService.getGlobalRoleDetail(query);
    }

    /** How many permissions of each heading each role has on. */
    @Get('globalroles/coverage')
    @UsePipes(strictPipe())
    async getGlobalRoleCoverage(@Query() query: globalRoleCoverageReq): Promise<globalRoleCoverageRow[] | globalRoleRefusal> {
        return await this.permissionService.getGlobalRoleCoverage(query);
    }

    /** Create or edit a global role with its permissions (nBasedOnRoleid null = start from Blank). */
    @Post('globalrole/save')
    @UsePipes(strictPipe())
    async saveGlobalRole(@Body() body: globalRoleSaveReq): Promise<globalRoleSaveRes> {
        return await this.permissionService.saveGlobalRole(body);
    }

    /** One page of the people in each case with their role (search, role and case filters). */
    @Get('userroles')
    @UsePipes(strictPipe())
    async getGlobalUserRoles(@Query() query: globalUserRolesReq): Promise<globalUserRolesRes> {
        return await this.permissionService.getGlobalUserRoles(query);
    }

    /**
     * One person's role in one case (the role only: no profile field, no team). Super admin only, also when the case
     * admin of that case calls it. The person's per-user permission exceptions in that case are reset to the new role's.
     */
    @Post('userrole')
    @UsePipes(strictPipe())
    async setGlobalUserRole(@Body() body: globalUserRoleSetReq): Promise<globalUserRoleSetRes> {
        return await this.permissionService.setGlobalUserRole(body);
    }
}
