import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { BundleCreationController } from '../../controllers/bundle/bundle-creation.controller';
import { BundleCreationService } from '../../services/bundle/bundle-creation.service';
import { SharedModule } from '../../shared/shared.module';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { AdminMiddleware } from '@app/global/middleware/admin.middleware';
import { WorkspaceCardMiddleware } from '../workspace-card/workspace-card.middleware';
import { RequestMethod } from '@nestjs/common';
import {
    DocsColumnsMiddleware, DocsCopyMiddleware, DocsEditDetailsMiddleware, DocsFolderMiddleware, DocsImportTabsMiddleware,
    DocsMoveMiddleware, DocsReferencesMiddleware, DocsRenameFileMiddleware, DocsSectionMiddleware,
} from './documents-card.middleware';
import { BundlesController } from '../../controllers/bundle/bundles.controller';
import { AssignController } from '../../controllers/assign/assign.controller';
import { AssignService } from '../../services/assign/assign.service';
import { ExportController } from '../../controllers/export/export.controller';
import { ExportService } from '../../services/export/export.service';
import { BullModule } from '@nestjs/bull';
import { ConfigModule, ConfigService } from '@nestjs/config';
import { deleteFilesProcessor } from '../../processor/delete-file.processor';
import { LogService } from '@app/global/utility/log/log.service';
import { WinstonConfigModule } from '@app/global/modules/winston.module';
import { RedisCacheService } from '../../services/redis-cache/redis-cache/redis-cache.service';
import { RedisCacheModule } from '../redis/redis.module';
import { copyFilesProcessor } from '../../processor/copy-file.processor';
import { DOCUMENTS_OPS, DOCUMENTS_OPTIONS, DocumentsService } from '@app/rt-features/documents';
import { CaseAccessModule } from '@app/global/case-access';
import { documentLinkSignerFromEnv } from '@app/global/utility/filesystem/document-link-signer';
@Module({
    imports: [
        SharedModule,
        // CaseAccessModule (global in coreapi.module.ts; imported here as team-setup.module.ts does, so the module stands
        // alone): the Task 20 read gates of assign/file_metadata and export/getfiledata.
        CaseAccessModule,
        BullModule.forRootAsync({
            imports: [ConfigModule],
            inject: [ConfigService],
            useFactory: async (config: ConfigService) => ({
                redis: {
                    port: Number(config.get('REDIS_PORT')),
                    host: config.get('REDIS_IP'),
                    password: config.get('REDIS_PASSWORD'),

                    // Redis persistence configuration
                    dir: config.get('REDIS_DB_DIR'),  // Custom drive path
                    dbfilename: config.get('REDIS_DB_FILE'),// 'custom-dump.rdb',
                    appendonly: 'yes',
                    appendfilename: 'custom-appendonly.aof',
                    appendfsync: 'everysec',
                }, //as RedisOptions
            }),
        }),

        BullModule.registerQueue({
            name: 'delete-files',
            defaultJobOptions: {
                removeOnComplete: true,
                removeOnFail: true,
            },
            limiter: {
                max: 1000, // Maximum number of jobs to keep in Redis
                duration: 60000, // Time window in milliseconds (e.g., 1 minute)
            },
        }), BullModule.registerQueue({
            name: 'copy-files',
            defaultJobOptions: {
                removeOnComplete: true,
                removeOnFail: false,
            },
            limiter: {
                max: 1000, // Maximum number of jobs to keep in Redis
                duration: 60000, // Time window in milliseconds (e.g., 1 minute)
            },
        }),
        WinstonConfigModule.forRoot('coreapi')
    ],
    controllers: [BundlesController, BundleCreationController, AssignController, ExportController],
    providers: [
        BundleCreationService, AssignService, ExportService, deleteFilesProcessor, copyFilesProcessor, LogService, RedisCacheService,
        // Phase 10c (shared-libraries plan): the eight document reads of BundlesController run in the shared DocumentsService
        // (@app/rt-features/documents, also mounted on realtime-server for the venue box); the SP port comes from
        // CloudPlatformModule in the app root. The file access gate keeps its env switch.
        DocumentsService,
        { provide: DOCUMENTS_OPS, useExisting: DocumentsService },
        // Signed document links (signed-doc-links plan, Phase 2): off unless DOC_SIGNED_URLS=on, and issued only while the
        // file access gate above is on as well.
        { provide: DOCUMENTS_OPTIONS, useValue: { fileAccessGuard: process.env.DOC_ACCESS_GUARD_ENABLED === 'true', linkSigner: documentLinkSignerFromEnv(process.env) } },
    ]
})
export class BundleCreationModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer
            .apply(JwtMiddleware)
            .forRoutes(BundlesController, BundleCreationController, AssignController, ExportController);
        // Documents card H2 (2026-12-11, owner D3 (a)): no screen calls setpermission; any member could give themselves
        // access to hidden documents. Super admin only.
        consumer
            .apply(AdminMiddleware)
            .forRoutes({ path: 'bundles-creations/setpermission', method: RequestMethod.POST });
        // H1 (2026-12-11) made sectionbuilder super admin only. Owner 2026-12-16: the admin Documents tab makes and renames
        // generic sections and Core Bundles for a super admin or a case admin with the key; delete stays super admin only.
        consumer.apply(DocsSectionMiddleware).forRoutes({ path: 'bundles-creations/sectionbuilder', method: RequestMethod.POST });
        // Documents card S1 (plan 2026-12-11-documents-card, owner D1 (a)): each Document Store write needs a case admin of
        // the case with View case and its key, every id in that one case; a private section's folders stay with their owner.
        const post = (p: string) => ({ path: `bundles-creations/${p}`, method: RequestMethod.POST });
        consumer.apply(DocsFolderMiddleware).forRoutes(post('bundlebuilder'));
        consumer.apply(DocsRenameFileMiddleware).forRoutes(post('renamefile'));
        consumer.apply(DocsEditDetailsMiddleware).forRoutes(post('updatebundledetail'));
        // Arrange sub-folders and Number tabs below a folder (plan tab-reference-assign-2026-12-14, owner D5): the same key.
        // GET folderorder is read only: a super admin or case admin of the case (service + procedure), as the tree itself.
        consumer.apply(DocsReferencesMiddleware).forRoutes(
            post('updatetab'), post('updatetag'),
            post('folderorder'), post('folderorder/reset'), post('autotab/preview'), post('autotab/apply'), post('autotab/undo'),
            // the start the dialog fills in (R2 2026-12-14): read only, but only for whoever may number
            post('autotab/start'),
        );
        consumer.apply(DocsColumnsMiddleware).forRoutes(post('updatedetails'));
        consumer.apply(DocsMoveMiddleware).forRoutes(post('movefiles'));
        consumer.apply(DocsCopyMiddleware).forRoutes(post('copyfiles'));
        consumer.apply(DocsImportTabsMiddleware).forRoutes(post('updatetabs'));
        // Workspace card (plan 2026-12-13-workspace-card): the key of each Workspace write or task read, after the sign-in.
        consumer.apply(WorkspaceCardMiddleware).forRoutes(AssignController);
    }
}