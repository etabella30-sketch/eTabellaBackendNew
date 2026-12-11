import { MiddlewareConsumer, Module, NestModule, RequestMethod } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { TeamSetupController } from '../../controllers/team/team-setup.controller';
import { TeamSetupService } from '../../services/team/team-setup/team-setup.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { TeamDataController } from '../../controllers/team/team-data.controller';
import { TeamDataService } from '../../services/team/team-data/team-data.service';
import { PasswordHashService } from '@app/global/utility/cryptography/password-hash.service';
import { CaseAccessModule } from '@app/global/case-access';
import { CaseAdminMiddleware } from '@app/global/middleware/case.admin.middleware';
import { AccessLimitAuditMiddleware } from '../../services/team/team-setup/access-limit-audit';

@Module({
    imports: [SharedModule, CaseAccessModule],
    controllers: [TeamDataController, TeamSetupController],
    providers: [TeamSetupService, TeamDataService, PasswordHashService],
})
export class TeamSetupModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer
            .apply(JwtMiddleware)
            .forRoutes(TeamSetupController, TeamDataController),
            // Task 27 R3: audits a refusal that ends the request before the service runs (CaseAdminMiddleware, the
            // validation pipe, the case access interceptor). Registered after JwtMiddleware, which stamps the actor.
            consumer
                .apply(AccessLimitAuditMiddleware)
                .forRoutes({ path: 'team-setup/accesslimit', method: RequestMethod.POST }),
            consumer
                .apply(CaseAdminMiddleware)
                .forRoutes(
                    { path: 'team-setup/teambuilder', method: RequestMethod.ALL },
                    { path: 'team-setup/teamdelete', method: RequestMethod.ALL },
                    // userbuilder / userdelete authorise in TeamSetupService: a user's own
                    // profile save carries no nCaseid, so a route-level case gate would block it.
                    { path: 'team-setup/assignteam', method: RequestMethod.ALL },
                    { path: 'team-setup/accesslimits', method: RequestMethod.ALL },
                    { path: 'team-setup/accesslimit', method: RequestMethod.ALL },
                    // Case Users Import / Export (owner 2026-12-10): super admin or Case Admin of nCaseid only.
                    { path: 'team-setup/members/bulk-add', method: RequestMethod.ALL },
                    { path: 'team-setup/members/export', method: RequestMethod.ALL },
                    { path: 'team-data/teamlist', method: RequestMethod.ALL },
                );
    }
}
