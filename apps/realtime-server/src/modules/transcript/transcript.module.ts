import { GlobalModule } from '@app/global';
import { KafkaSharedModule } from '@app/global/modules/kafka-shared.module';
import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { TranscriptController } from '../../controllers/transcript/transcript.controller';
import { DbService } from '@app/global/db/pg/db.service';
import { QueryBuilderService } from '@app/global/db/pg/query-builder.service';
import { LogService } from '@app/global/utility/log/log.service';
import { TranscriptService } from '../../services/transcript/transcript.service';
import { DateTimeService } from '@app/global/utility/date-time/date-time.service';
import { ExporttranscriptService } from 'apps/realtime-server/src/services/exporttranscript/exporttranscript.service';
import { UtilityService } from '../../services/utility/utility.service';
import { TranscriptHtmlService } from '../../services/transcript/transcript-html.service';
import { ThemeCssService } from '../../services/transcript/theme-css.service';
import { RealtimeAdminMiddleware, RealtimeAuthInjectMiddleware } from '../../middleware/realtime-auth.middleware';
import { TRANSCRIPT_ADMIN_ROUTES } from '../../middleware/realtime-auth.routes';
import { RedisModule } from '@nestjs-modules/ioredis';
import { ConfigService } from '@nestjs/config';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { UsersService } from '../../services/users/users.service';
import { WebSocketModule } from '@app/global/modules/websocket.module';
import { GenerateWordIndexService } from '../../services/exporttranscript/generate_word_index/generate_word_index.service';
import { TranscriptpublishService } from '../../services/transcript/transcript_publish.service';
import { VerifypdfService } from '../../services/transcript/verifypdf/verifypdf.service';
import { FileVersionService } from '../../services/transcript/file-version/file-version.service';
import { filecopyService } from '../../services/transcript/filecopy/filecopy.service';
import { ConversionJsService } from '../../services/conversion.js/conversion.js.service';
import { FeedDataService } from '../../services/feed-data/feed-data.service';
import { AnnotTransferService } from '../../services/annot-transfer/annot-transfer.service';
import { FactController } from '../../controllers/fact/fact.controller';
import { ReaderCardMiddleware } from '../../middleware/reader-card.middleware';
import { RealtimeCardMiddleware } from '../../middleware/realtime-card.middleware';
import { WorkspaceCardMiddleware } from '../../middleware/workspace-card.middleware';
import { FactService } from '../../services/fact/fact.service';
import { DoclinkService } from '../../services/doclink/doclink.service';
import { DocLinkController, DocLinkHttpModule, DocLinkLiveController } from '@app/rt-features/doclink';
import { CaseTeamDocLinkService } from '../../services/doclink/case-team-doclink.service';
import { RealtimeTeamUsersController, TeamUsersRealtimeHttpModule, TeamUsersService } from '@app/rt-features/team-users';
import { FactsheetController, FactsheetLiveController, FactsheetRealtimeHttpModule } from '@app/rt-features/factsheet';
import { CaseTeamFactsheetService } from '../../services/factsheet/case-team-factsheet.service';
import { OpenFgaService } from '../../services/open-fga/open-fga.service';
// import { FactFgaService } from '../../services/fact-fga/fact-fga.service';
// import { DocFgaService } from '../../services/doc-fga/doc-fga.service';
// import { IssueFgaService } from '../../services/issue-fga/issue-fga.service';

@Module({
  imports: [
    GlobalModule,
    // GET factsheet/teamusers is the shared team-users feature (shared-libraries plan Phase 5): @app/rt-features'
    // RealtimeTeamUsersController over TeamUsersService, the kernel ports bound by CloudPlatformModule in the root.
    TeamUsersRealtimeHttpModule.register({ operations: TeamUsersService }),
    // The Full Fact editor, factsheet/* (shared-libraries plan Phase 7a): the shared FactsheetController (the eight
    // routes the venue box relays too) and FactsheetLiveController (permissions, unshare, factannotation: cloud only)
    // over FactsheetService; its @MarkWrite handlers run through MarkEventsModule's MARK_WRITE_HOOK.
    // Task 26 (C1 reads): the reads go through CaseTeamFactsheetService, the shared FactsheetService with the case team
    // in front (platform admin, active member, or the session-assigned owner; the box's edge-token relays included).
    // rt-edge binds its own relay, never this class.
    FactsheetRealtimeHttpModule.register({ operations: CaseTeamFactsheetService, mount: 'live' }),
    // DocLinks, doclink/* (shared-libraries plan Phase 8): the shared DocLinkController (the three routes the venue box
    // relays too) and DocLinkLiveController (docshared: cloud only) over DocLinkService for the reads and this app's
    // DoclinkService for the two writes (its create gate and et_doc_delete variant); @MarkWrite through MarkEventsModule.
    // Task 20 fix round 3 (B2): the reads go through CaseTeamDocLinkService, the shared DocLinkService with the case team
    // in front of docdetail and docshared (platform admin, active member, or the session-assigned owner; the box's
    // edge-token docdetail keeps the shared rule). rt-edge binds its own relay, never this class.
    DocLinkHttpModule.register({ operations: CaseTeamDocLinkService, writes: DoclinkService, mount: 'live' }),
    KafkaSharedModule, WebSocketModule,
    RedisModule.forRootAsync({
      inject: [ConfigService],
      useFactory: async (config: ConfigService) => ({
        type: 'single',
        url: config.get('REDIS_URL'),
      }),
    }),
  ],
  controllers: [TranscriptController, FactController],
  providers: [DbService, QueryBuilderService, ConfigService, LogService, TranscriptService, DateTimeService,
    ExporttranscriptService, UtilityService, TranscriptHtmlService, ThemeCssService, RedisDbService, UsersService,
    GenerateWordIndexService, TranscriptpublishService, VerifypdfService, filecopyService, FileVersionService, ConversionJsService, FeedDataService, AnnotTransferService,
    FactService, 
    // FactFgaService,
     DoclinkService,
      // OpenFgaService, 
    // IssueFgaService,
    // DocFgaService
  ],
  exports: [TranscriptService, UtilityService, ConfigService,
    // OpenFgaService, 
    // IssueFgaService, 
    // DocFgaService
  ] // Exporting the provider
})
export class TranscriptModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer
      .apply(RealtimeAuthInjectMiddleware)
      .forRoutes(TranscriptController,
        FactController,
        DocLinkController, DocLinkLiveController, FactsheetController, FactsheetLiveController, RealtimeTeamUsersController
      );
    // Registered after the auth middleware above, which sets req.user for these routes.
    consumer.apply(RealtimeAdminMiddleware).forRoutes(...TRANSCRIPT_ADMIN_ROUTES);
    // Reader and analysis card (plan 2026-12-11): the card keys of the fact, factsheet and DocLink routes, after the
    // sign-in above (req.user).
    consumer.apply(ReaderCardMiddleware).forRoutes(FactController, FactsheetController, DocLinkController);
    // Workspace card (plan 2026-12-13): the task reads of a fact need View tasks, after the sign-in above.
    consumer.apply(WorkspaceCardMiddleware).forRoutes(FactController, FactsheetController);
    // Realtime card (plan 2026-12-13): Quick Mark and Mark in Realtime on the fact and DocLink writes of a live
    // session, after the sign-in above.
    consumer.apply(RealtimeCardMiddleware).forRoutes(FactController, DocLinkController);
  }
}
