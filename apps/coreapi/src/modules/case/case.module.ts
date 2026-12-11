import { MiddlewareConsumer, Module, NestModule, RequestMethod } from '@nestjs/common';
import { CaseController } from '../../controllers/case/case.controller';
import { CaseService } from '../../services/case/case.service';
import { SharedModule } from '../../shared/shared.module';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { FilesystemService } from '@app/global/utility/filesystem/filesystem.service';
import { AdminMiddleware } from '@app/global/middleware/admin.middleware';
import { CaseDeleteMiddleware, CaseEditMiddleware, CaseViewMiddleware } from './case-card.middleware';

@Module({
    imports: [SharedModule],
    controllers: [CaseController],
    providers: [CaseService, FilesystemService],
})
export class CaseModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer
            .apply(JwtMiddleware)
            .forRoutes(CaseController);
        // The Case card (2026-12-11, D6/D7, plan C2): edit needs Edit case details and View case, the case read needs
        // View case; create and delete stay the super admin's. See case-card.middleware.ts.
        consumer.apply(CaseDeleteMiddleware).forRoutes({ path: 'case/casedelete', method: RequestMethod.ALL });
        consumer.apply(CaseEditMiddleware).forRoutes({ path: 'case/casebuilder', method: RequestMethod.ALL });
        consumer.apply(CaseViewMiddleware).forRoutes({ path: 'case/casedetail', method: RequestMethod.ALL });
    }
}