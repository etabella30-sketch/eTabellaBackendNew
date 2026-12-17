import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseSaveTransactionInterceptor } from '@app/global/interceptor/case-save-transaction.interceptor';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { documentLinkSignerFromEnv } from '@app/global/utility/filesystem/document-link-signer';

import { RealtimeServerController } from './realtime-server.controller';
import { CaseModeController } from './controllers/case-mode/case-mode.controller';
import { CaseParticipantsController } from './controllers/case-participants/case-participants.controller';
import { RealtimeServerService } from './realtime-server.service';
import { ConfigService } from '@nestjs/config';
import { QueryBuilderService } from '@app/global/db/pg/query-builder.service';
import { DbService } from '@app/global/db/pg/db.service';
import { SessionController } from './controllers/session/session.controller';
import { AuthEventsController } from './controllers/auth-events/auth-events.controller';
import { RealtimeEntryController } from './controllers/session/realtime-entry.controller';
import { RealtimeEntryService } from './services/session/realtime-entry.service';
import { SessionService } from './services/session/session.service';
import { EclipseSessionService } from './services/eclipse-session/eclipse-session.service';
import { EclipseTcpIngestService } from './services/eclipse-ingest/eclipse-tcp-ingest.service';
import { DateTimeService } from '@app/global/utility/date-time/date-time.service';
import { SchedulerService } from '@app/global/utility/scheduler/scheduler.service';
import { SocketService } from './socket/socket.service';
import { EventsGateway } from './events/events.gateway';
import { WebSocketModule } from '@app/global/modules/websocket.module';
import { SavedataService } from '@app/global/utility/savedata/savedata.service';
import { StreamDataService } from '@app/global/utility/stream-data/stream-data.service';
import { FirebaseService } from './services/firebase/firebase.service';
import { IssueController } from './controllers/issue/issue.controller';
import { ReaderCardMiddleware } from './middleware/reader-card.middleware';
import { RealtimeCardMiddleware } from './middleware/realtime-card.middleware';
import { WorkspaceCardMiddleware } from './middleware/workspace-card.middleware';
import { PresentationCardMiddleware } from './middleware/presentation-card.middleware';
import { IssueService } from './services/issue/issue.service';
import { UsersService } from './services/users/users.service';
import { AnnotTransferService } from './services/annot-transfer/annot-transfer.service';
import { ExportService } from './services/export/export.service';
import { UtilityService } from './services/utility/utility.service';
import { ConversionJsService } from './services/conversion.js/conversion.js.service';
import { FileproviderService } from './services/fileprovider/fileprovider.service';
import { SyncController } from './controllers/sync/sync.controller';
import { SyncService } from './services/sync/sync.service';
import { KafkaModule } from '@app/global/modules/kafka.module';
import { KafkaSharedModule } from '@app/global/modules/kafka-shared.module';
import { UploadController } from './controllers/upload/upload.controller';
import { FeedDataService } from './services/feed-data/feed-data.service';
import { RedisModule } from '@nestjs-modules/ioredis';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { GlobalModule } from '@app/global';
import { CloudPlatformModule, LegacyEnvelope } from '@app/platform-cloud';
import { TEAM_USERS_LEGACY_SHAPES } from '@app/rt-features/team-users';
import { FACTSHEET_LEGACY_SHAPES } from '@app/rt-features/factsheet';
import { MarkNavigatorController, MarkNavigatorHttpModule, MarkNavigatorService } from '@app/rt-features/marknav';
import { IssuesController, IssuesHttpModule, IssuesService } from '@app/rt-features/issues';
import { CODE_TABLE_LEGACY_SHAPES, CodeTableRealtimeHttpModule, CodeTableService, RealtimeCodeTableController } from '@app/rt-features/code-tables';
import { COMMENTS_LEGACY_SHAPES, CommentsController, CommentsHttpModule, CommentsService } from '@app/rt-features/comments';
import { DOCUMENTS_LEGACY_SHAPES, DocumentsController, DocumentsHttpModule, DocumentsService } from '@app/rt-features/documents';
import { DOCLINK_LEGACY_SHAPES } from '@app/rt-features/doclink';
import { LogService } from '@app/global/utility/log/log.service';
import { WinstonConfigModule } from '@app/global/modules/winston.module';
import { TranscriptModule } from './modules/transcript/transcript.module';
import { TranscriptExportFileController } from './controllers/transcript/transcript-exportfile.controller';
import { FeedController } from './controllers/feed/feed.controller';
import { FeedService } from './feed/feed.service';
import { MarknavController } from './controllers/marknav/marknav.controller';
import { MarkNavNeedsReviewController } from './controllers/marknav/needs-review.controller';
import { MarknavService } from './services/marknav/marknav.service';
import { MarksService } from './services/marks/marks.service';
// The Full Fact editor (factsheet/*) is the shared @app/rt-features/factsheet feature, mounted by TranscriptModule
// (shared-libraries plan Phase 7a).
// import { IssueFgaService } from './services/issue-fga/issue-fga.service';
// import { FactFgaService } from './services/fact-fga/fact-fga.service';
import { OpenFgaService } from './services/open-fga/open-fga.service';
import { FactController } from './controllers/fact/fact.controller';
import { FactService } from './services/fact/fact.service';
import { LiveQfactCompletionService } from './services/fact/live-qfact-completion';
import { CaseTupleController } from './controllers/case-tuple/case-tuple.controller';
import { CaseTupleService } from './services/case-tuple/case-tuple.service';
// import { DocFgaService } from './services/doc-fga/doc-fga.service';
import { SessionJobService } from './services/session-job/session-job.service';
import { ScheduleModule } from '@nestjs/schedule';
import { EdgeModule } from './edge/edge.module';
import { MarkEventsModule } from './services/marks/mark-events.module';
import { EDGE_VIEWER_PROVIDER } from './events/edge-viewer.provider';
import {
  RealtimeAdminMiddleware,
  RealtimeAuthMiddleware,
  RealtimeServiceOrAdminMiddleware,
  RealtimeTargetUserMiddleware,
  RealtimeVenueAuthMiddleware,
} from './middleware/realtime-auth.middleware';
import {
  SERVICE_OR_ADMIN_ROUTES,
  SESSION_ADMIN_ROUTES,
  TARGET_USER_ROUTES,
  UPLOAD_ADMIN_ROUTES,
  VENUE_SESSION_ROUTES,
} from './middleware/realtime-auth.routes';

@Module({
  imports: [
    GlobalModule,
    // Per-case access limit: the cached gate CaseAccessInterceptor asks (inert unless CASE_ACCESS_ENFORCE is 'true').
    CaseAccessModule,
    // The kernel ports of the shared features (@app/rt-features) over this app's DbService; failures of a moved
    // route keep its old body through the legacy shapes (shared-libraries plan Phase 5, D7).
    CloudPlatformModule.forRoot({ envelope: new LegacyEnvelope({ legacyShape: { ...TEAM_USERS_LEGACY_SHAPES, ...FACTSHEET_LEGACY_SHAPES, ...DOCLINK_LEGACY_SHAPES, ...CODE_TABLE_LEGACY_SHAPES, ...COMMENTS_LEGACY_SHAPES, ...DOCUMENTS_LEGACY_SHAPES } }) }),
    // GET marknav/all and marknav/quickmarklist are the shared Mark Navigator feature (shared-libraries plan Phase 8):
    // @app/rt-features' MarkNavigatorController over MarkNavigatorService (the realtime SPs over SP_EXECUTOR).
    MarkNavigatorHttpModule.register({ operations: MarkNavigatorService }),
    // The claims + issues list and the eight issue / claim writes the venue box relays are the shared issues feature
    // (shared-libraries plan Phase 9): IssuesController over IssuesService, the team rule on the list (D3).
    IssuesHttpModule.register({ operations: IssuesService }),
    // GET issue/dynamiccombo (the code tables, which the venue box relays here for its /coreapi/common/getcode) is the
    // shared code-tables feature (shared-libraries plan Phase 10, D12): RealtimeCodeTableController over CodeTableService.
    CodeTableRealtimeHttpModule.register({ operations: CodeTableService }),
    // GET comments/grid and POST comments/add (the fact comments, which the venue box relays here for its
    // /coreapi/comments/*) are the shared comments feature (shared-libraries plan Phase 10, D12): CommentsController
    // over CommentsService, the same bodies and the same `factsheet-comments` broadcast as coreapi's.
    CommentsHttpModule.register({ operations: CommentsService, mount: 'box' }),
    // bundles/* (the Evidence tree, folder documents and search, the section index, one file's data) exist here for the
    // venue box's DocLink picker and document dock (shared-libraries plan Phase 10c, D12): DocumentsController over
    // DocumentsService, the same reads coreapi serves; the file access gate follows coreapi's DOC_ACCESS_GUARD_ENABLED,
    // and signed document links coreapi's DOC_SIGNED_URLS (signed-doc-links plan, Phase 2; issued only with the gate on).
    DocumentsHttpModule.register({ operations: DocumentsService, fileAccessGuard: process.env.DOC_ACCESS_GUARD_ENABLED === 'true', linkSigner: documentLinkSignerFromEnv(process.env) }),
    ScheduleModule.forRoot(),
    KafkaSharedModule,
    // KafkaModule.register('etabella-realtimeserver', 'realtimeserver-group'),
    WebSocketModule,
    // No ServeStaticModule (R4-005, RT QA 2026-10-28): its loader registered app.get('*', sendFile(index.html))
    // behind every route, so an unknown path under a route root (/doclink/shared) ended in ENOENT and a 500 that
    // named the server's file system path. No static folder is public (Task 23 closed realtime-transcripts/exports):
    // main.ts installs the guards (middleware/realtime-http-surface.ts) and every static path answers 404.
    RedisModule.forRootAsync({
      inject: [ConfigService],
      useFactory: async (config: ConfigService) => ({
        type: 'single',
        url: config.get('REDIS_URL'),
      }),
    }),
    
    WinstonConfigModule.forRoot('upload'),TranscriptModule,
    // RT venue edge box (spec rev 3 RS/edge); inert unless EDGE_ENABLED=1.
    EdgeModule,
    // Live mark sync (user decision 2026-10-05): "the marks of this session changed" to the people who can see a
    // changed mark, and c.marks to the session's venue box. Global (the mark routes live in TranscriptModule too);
    // RT_MARK_EVENTS=0 turns it off.
    MarkEventsModule,
  ],
  // TranscriptExportFileController (GET transcript/exportfile, Task 23) sits here rather than in TranscriptModule: it
  // needs CaseAccessModule's gate, which this module imports.
  controllers: [RealtimeEntryController, CaseModeController, CaseParticipantsController, FeedController,RealtimeServerController, SessionController, IssueController, SyncController, UploadController, MarknavController, MarkNavNeedsReviewController, FactController, CaseTupleController, AuthEventsController, TranscriptExportFileController],
  providers: [
    // The access check goes first: a refused request must not open a transaction or do any work.
    { provide: APP_INTERCEPTOR, useClass: CaseAccessInterceptor },
    { provide: APP_INTERCEPTOR, useClass: CaseSaveTransactionInterceptor }, RealtimeServerService, DbService, QueryBuilderService, ConfigService, EventsGateway,
    // Venue-box state for cloud viewers (edge-status, snapshot rev, D14 alerts); see events/edge-viewer.provider.ts.
    EDGE_VIEWER_PROVIDER,
    RealtimeEntryService, SessionService, EclipseSessionService, EclipseTcpIngestService, DateTimeService, SchedulerService, SocketService, StreamDataService, SavedataService, FirebaseService,
    IssueService, 
    // IssueFgaService, 
    FactService, LiveQfactCompletionService, 
    // FactFgaService, 
    // OpenFgaService,
     UsersService, AnnotTransferService, ExportService, UtilityService, ConversionJsService, FileproviderService, SyncService, FeedDataService,
    RedisDbService,LogService,TranscriptModule, FeedService, MarknavService, MarksService, CaseTupleService, SessionJobService
    // , DocFgaService
  ],
  exports: [] // Exporting the provider
})
export class RealtimeServerModule implements NestModule {
  // Transcript/Fact/Doclink/Factsheet are wired in TranscriptModule. forRoutes() names controllers
  // and explicit routes only; main.ts installs the pre-routing guards that cover the static paths (HEAD
  // refused; the static allowlist in middleware/realtime-http-surface.ts is empty since Task 23, so every
  // static path answers 404).
  configure(consumer: MiddlewareConsumer) {
    consumer
      .apply(RealtimeAuthMiddleware)
      .exclude(...VENUE_SESSION_ROUTES, ...SERVICE_OR_ADMIN_ROUTES, ...TARGET_USER_ROUTES)
      .forRoutes(RealtimeEntryController, CaseModeController, CaseParticipantsController, IssueController, IssuesController, RealtimeCodeTableController, CommentsController, DocumentsController, MarknavController, MarkNavNeedsReviewController, MarkNavigatorController, FeedController, UploadController, CaseTupleController, SessionController, TranscriptExportFileController);
    // Registered after the auth middleware above, which sets req.user for these routes.
    // Reader and analysis card (plan 2026-12-11): the card keys of the issue / claim / mark / comment writes. After the
    // sign-in above (req.user); wired here only, so the venue box (rt-edge) keeps today's rules.
    consumer.apply(ReaderCardMiddleware).forRoutes(IssueController, IssuesController, CommentsController);
    // Workspace card (plan 2026-12-13): switching to Advanced mode needs Use Advanced mode. After the sign-in above;
    // wired here only, so the venue box keeps today's rules.
    consumer.apply(WorkspaceCardMiddleware).forRoutes(CaseModeController);
    // Realtime card (plan 2026-12-13): Quick Mark on the issue quick mark routes, Open the live feed on the live feed
    // reads. After the sign-in above; wired here only, so the venue box keeps today's rules.
    consumer.apply(RealtimeCardMiddleware).forRoutes(IssueController, FeedController, SessionController);
    // Presentation card (plan 2026-12-13): View participants on the case participant list. After the sign-in above;
    // a venue box relay keeps today's rules.
    consumer.apply(PresentationCardMiddleware).forRoutes(CaseParticipantsController);
    consumer.apply(RealtimeAdminMiddleware).forRoutes(...SESSION_ADMIN_ROUTES, ...UPLOAD_ADMIN_ROUTES);
    consumer.apply(RealtimeVenueAuthMiddleware).forRoutes(SyncController, ...VENUE_SESSION_ROUTES);
    consumer.apply(RealtimeServiceOrAdminMiddleware).forRoutes(...SERVICE_OR_ADMIN_ROUTES);
    consumer.apply(RealtimeTargetUserMiddleware).forRoutes(...TARGET_USER_ROUTES);
  }
}
