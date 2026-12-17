import { MiddlewareConsumer, Module, NestModule, RequestMethod } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { PermissionController } from '../../controllers/permission/permission.controller';
import { PermissionService } from '../../services/permission/permission/permission.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { CaseAdminMiddleware } from '@app/global/middleware/case.admin.middleware';
import { AdminMiddleware } from '@app/global/middleware/admin.middleware';
import {
    AccessPersonMiddleware, AccessPersonResetMiddleware, AccessReadMiddleware, AccessRoleBuilderMiddleware, AccessRoleResetMiddleware,
    AccessRoleSaveMiddleware, AccessTeamMiddleware,
} from './access-card.middleware';

/** The permission release switches are global, not per case: super admin only (et_pm_enforcement_* check it again). */
const SWITCH_ROUTES = [
    { path: 'permission/enforcement', method: RequestMethod.GET },
    { path: 'permission/enforcement', method: RequestMethod.POST },
];

/**
 * The global "Roles & permissions" page (owner decision D5, 2026-12-04): global roles, their templates, apply to all
 * cases, the users-with-roles list and the role change of one person in one case. Super admin only (each et_global_*
 * function checks it again); permission/userrole names a case, but the case admin of that case does not reach it.
 */
const GLOBAL_ROLE_ROUTES = [
    { path: 'permission/globalroles', method: RequestMethod.GET },
    { path: 'permission/globalrole', method: RequestMethod.POST },
    { path: 'permission/globalrole/template', method: RequestMethod.POST },
    { path: 'permission/globalrole/apply-preview', method: RequestMethod.GET },
    { path: 'permission/globalrole/apply', method: RequestMethod.POST },
    { path: 'permission/userroles', method: RequestMethod.GET },
    { path: 'permission/userrole', method: RequestMethod.POST },
    // The role catalogue and the role save (2026-12-09, role creation flow).
    { path: 'permission/catalogue', method: RequestMethod.GET },
    { path: 'permission/globalrole/detail', method: RequestMethod.GET },
    { path: 'permission/globalroles/coverage', method: RequestMethod.GET },
    { path: 'permission/globalrole/save', method: RequestMethod.POST },
];

/** Roles and access card (2026-12-11): case-level routes no screen uses; a super admin's alone. */
const UNUSED_ROUTES = [
    { path: 'permission/rolestatus', method: RequestMethod.POST },
    { path: 'permission/userpermission', method: RequestMethod.GET },
    { path: 'permission/usermanage', method: RequestMethod.POST },
    { path: 'permission/updatequota', method: RequestMethod.POST },
    { path: 'permission/updatemodule', method: RequestMethod.POST },
];
/** Roles and access card (2026-12-11): the role and permission reads of a case; View case for a case admin. */
const ACCESS_READ_ROUTES = [
    { path: 'permission/rolepermission', method: RequestMethod.GET },
    { path: 'permission/rolemodules', method: RequestMethod.GET },
    { path: 'permission/caserole/detail', method: RequestMethod.GET },
    { path: 'permission/caseroles/coverage', method: RequestMethod.GET },
    { path: 'permission/caserole/catalogue', method: RequestMethod.GET },
    { path: 'permission/usermodules', method: RequestMethod.GET },
    { path: 'permission/usercatalogue', method: RequestMethod.GET },
    { path: 'permission/teamcatalogue', method: RequestMethod.GET },
    { path: 'permission/teammodules', method: RequestMethod.GET },
];
const post = (path: string) => ({ path: `permission/${path}`, method: RequestMethod.POST });
@Module({
    imports: [SharedModule],
    controllers: [PermissionController],
    providers: [PermissionService],
})
export class PermissionModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer
            .apply(JwtMiddleware)
            .forRoutes(PermissionController);
        // Managing a case's roles and user permissions needs case-admin rights in that
        // nCaseid. The four excluded reads return only the caller's own permissions
        // (et_pm_get_case_permission / et_pm_get_user_permission key on nMasterid) and
        // every user's UI calls them. The switch and global role routes carry no case: super admin below.
        consumer
            .apply(CaseAdminMiddleware)
            .exclude(
                { path: 'permission/casepermission', method: RequestMethod.GET },
                { path: 'permission/permissionlist', method: RequestMethod.GET },
                // The caller's own admin scope (2026-12-11a): et_pm_my_admin / et_pm_my_catalogue key on nMasterid.
                { path: 'permission/myadmin', method: RequestMethod.GET },
                { path: 'permission/mycatalogue', method: RequestMethod.GET },
                ...SWITCH_ROUTES,
                ...GLOBAL_ROLE_ROUTES,
            )
            .forRoutes(PermissionController);
        consumer
            .apply(AdminMiddleware)
            .forRoutes(...SWITCH_ROUTES, ...GLOBAL_ROLE_ROUTES);
        // Roles and access card (plan 2026-12-11-roles-and-access-card, owner R1-R4): after CaseAdminMiddleware, the
        // function's key for a case admin, never the Case Admin role, only keys the case admin holds, and the person rule.
        consumer.apply(AdminMiddleware).forRoutes(...UNUSED_ROUTES);
        consumer.apply(AccessReadMiddleware).forRoutes(...ACCESS_READ_ROUTES);
        consumer.apply(AccessRoleBuilderMiddleware).forRoutes(post('rolebuilder'));
        consumer.apply(AccessRoleSaveMiddleware).forRoutes(post('caserole/save'));
        consumer.apply(AccessRoleResetMiddleware).forRoutes(post('caserole/reset'));
        consumer.apply(AccessPersonMiddleware).forRoutes(post('usercatalogueoverride'), post('useroverride'));
        consumer.apply(AccessPersonResetMiddleware).forRoutes(post('resetpermission'));
        consumer.apply(AccessTeamMiddleware).forRoutes(post('teamcatalogueoverride'), post('teamoverride'));
    }
}

