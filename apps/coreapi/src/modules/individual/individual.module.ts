import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { IndividualController } from '../../controllers/individual/individual.controller';
import { IndividualService } from '../../services/individual/individual.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { FactController } from '../../controllers/fact/fact.controller';
import { FactService } from '../../services/fact/fact.service';
import { WeblinkController } from '../../controllers/weblink/weblink.controller';
import { DocLinkController, DocLinkHttpModule } from '@app/rt-features/doclink';
import { DoclinkService } from '../../services/doclink/doclink.service';
import { CaseTeamDocLinkService } from '../../services/doclink/case-team-doclink.service';
import { WeblinkService } from '../../services/weblink/weblink.service';
import { HttpModule } from '@nestjs/axios';
import { TaskController } from '../../controllers/task/task.controller';
import { TaskService } from '../../services/task/task.service';
import { TagController } from '../../controllers/tag/tag.controller';
import { TagService } from '../../services/tag/tag.service';
import { CaseAccessModule } from '@app/global/case-access';
// import { TaskfgaService } from '../../services/fga/taskfga/taskfga.service';
// import { FactFgaService } from '../../services/fact-fga/fact-fga.service';

@Module({
    // doclink/insertdoc, docdelete and docdetail are the shared DocLink feature (shared-libraries plan Phase 8): the shared
    // DocLinkController over DocLinkService for the read and this app's DoclinkService for the two writes (its create gate
    // and public.et_doc_delete, which deletes one link at a time through nDMLids). mount 'rows': coreapi never served docshared.
    // CaseAccessModule (global in coreapi.module.ts; imported here as team-setup.module.ts does, so the module stands alone):
    // weblink/insertweb's create gate needs CaseAccessGateService. Task 19.
    // Task 20 fix round 1 (review I1): the reads go through CaseTeamDocLinkService, the shared DocLinkService with
    // docdetail limited to DocLinks of cases the caller is an active member of (or a platform admin).
    imports: [SharedModule, HttpModule, CaseAccessModule, DocLinkHttpModule.register({ operations: CaseTeamDocLinkService, writes: DoclinkService, mount: 'rows' })],
    controllers: [IndividualController, FactController, WeblinkController, TaskController, TagController],
    providers: [IndividualService, FactService, DoclinkService, WeblinkService, TaskService, TagService
        // ,TaskfgaService
        // ,FactFgaService
    ],
})
export class IndividualModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer
            .apply(JwtMiddleware)
            .forRoutes(IndividualController, FactController, DocLinkController, WeblinkController, TaskController, TagController);

    }
}
