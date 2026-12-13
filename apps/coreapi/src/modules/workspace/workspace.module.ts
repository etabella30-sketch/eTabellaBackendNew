import { MiddlewareConsumer, Module, NestModule, RequestMethod } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { WorkspaceController } from '../../controllers/workspace/workspace.controller';
import { WorkspaceService } from '../../services/workspace/workspace.service';
import { SidenavController } from '../../controllers/sidenav/sidenav.controller';
import { SidenavService } from '../../services/sidenav/sidenav.service';
import { ReaderPrivateGroupsMiddleware } from '../reader-card/reader-card.middleware';
import { WorkspaceCardMiddleware } from '../workspace-card/workspace-card.middleware';
import { PresentationCardMiddleware } from '../presentation-card/presentation-card.middleware';
// import { ContactFgaService } from '../../services/contact-fga/contact-fga.service';
// import { TaskfgaService } from '../../services/fga/taskfga/taskfga.service';

@Module({
  imports: [SharedModule],
  controllers: [WorkspaceController, SidenavController],
  providers: [WorkspaceService, SidenavService, 
    // ContactFgaService,
    // TaskfgaService
  ]
})
export class WorkspaceModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer
      .apply(JwtMiddleware)
      .forRoutes(WorkspaceController, SidenavController);
    // Reader and analysis card (2026-12-11): create / rename / delete a Private Analysis Group needs its key. After
    // JwtMiddleware, which sets the token user and req.isAdmin.
    consumer.apply(ReaderPrivateGroupsMiddleware).forRoutes({ path: 'workspace/private-groups', method: RequestMethod.POST });
    // Workspace card (plan 2026-12-13-workspace-card): the key of each Workspace write or task read, after the sign-in.
    consumer.apply(WorkspaceCardMiddleware).forRoutes(WorkspaceController, SidenavController);
    // Presentation card (plan 2026-12-13-presentation-card): View participants on the participant reads, after the sign-in.
    consumer.apply(PresentationCardMiddleware).forRoutes(WorkspaceController);
  }
}
