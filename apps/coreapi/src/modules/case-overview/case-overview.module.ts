import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { CaseOverviewController } from '../../controllers/case-overview/case-overview.controller';
import { CaseOverviewService } from '../../services/case-overview/case-overview.service';

/** Admin > Case > Overview (plan .superpowers/sdd/2026-12-16-case-overview). */
@Module({
    imports: [SharedModule],
    controllers: [CaseOverviewController],
    providers: [CaseOverviewService],
})
export class CaseOverviewModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        // Every route signed in; the scope (case / team) is decided by CaseOverviewService, the case by the global gate.
        consumer.apply(JwtMiddleware).forRoutes(CaseOverviewController);
    }
}
