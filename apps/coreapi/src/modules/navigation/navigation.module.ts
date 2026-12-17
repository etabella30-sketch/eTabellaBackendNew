import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { NavigationController } from '../../controllers/navigation/navigation.controller';
import { NavigationService } from '../../services/navigation/navigation.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { FilterService } from '../../services/filter/filter.service';
import { CaseAccessModule } from '@app/global/case-access';
import { WorkspaceCardMiddleware } from '../workspace-card/workspace-card.middleware';

@Module({
    // CaseAccessModule (global in coreapi.module.ts; imported here as team-setup.module.ts does, so the module stands
    // alone): the Task 20 read gate of navigation/sharedusers.
    imports: [SharedModule, CaseAccessModule],
    controllers: [NavigationController],
    providers: [NavigationService,FilterService],
})
export class NavigationModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer
            .apply(JwtMiddleware)
            .forRoutes(NavigationController);
        // Workspace card (plan 2026-12-13-workspace-card): the key of each Workspace write or task read, after the sign-in.
        consumer.apply(WorkspaceCardMiddleware).forRoutes(NavigationController);
    }
}
