import { Body, Controller, Get, Post, Query, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { PermissionService } from '../../services/permission/permission/permission.service';
import { enforcementListReq, enforcementRow, enforcementSetReq, enforcementSetRes, roleBuilderReq, roleBuilderRes, roleModuleReq, roleModuleRes, roleModuleResetReq, roleModuleUpdateReq, roleModuleUpdateRes, rolePermissionReq, roleStatusReq, roleStatusRes, userModuleReq, userModuleRes, userPermissionListReq, userPermissionReq, userQuotaReq, userQuotaRes, userStatusReq, userStatusRes } from '../../interfaces/permissions.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';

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
    async deleteCase(@Body() body: roleStatusReq): Promise<roleStatusRes> {
        return await this.permissionService.updateStatus(body);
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
    async updateModule(@Body() body: roleModuleUpdateReq): Promise<roleModuleUpdateRes> {
        return await this.permissionService.updateModule(body);
    }


    @Get('userpermission')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getUserpermission(@Query() query: userPermissionReq): Promise<any> {
        return await this.permissionService.getUserPermission(query);
    }

    @Post('usermanage')
    @UseInterceptors(LogInterceptor)
    @ApiId(41)
    async userStatusManage(@Body() body: userStatusReq): Promise<userStatusRes> {
        return await this.permissionService.updateUserStatus(body);
    }


    @Post('updatequota')
    async updateUserQuota(@Body() body: userQuotaReq): Promise<userQuotaRes> {
        return await this.permissionService.updateUserQuota(body);
    }

    @Get('permissionlist')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getUserpermissionList(@Query() query: userPermissionListReq): Promise<any> {
        return await this.permissionService.getUserpermissionList(query);
    }
    
    @Post('resetpermission')
    async resetPermission(@Body() body: roleModuleResetReq): Promise<userQuotaRes> {
        return await this.permissionService.resetPermission(body);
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
}
