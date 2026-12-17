import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { ProcessesController } from '../../controllers/processes/processes.controller';
import { ProcessesService } from '../../services/processes/processes.service';

/** Admin > Processes (plan qa-reports/auto-hyperlink-2026-12-15, phase A). */
@Module({
    imports: [SharedModule],
    controllers: [ProcessesController],
    providers: [ProcessesService],
})
export class ProcessesModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        // Every route signed in; the view (all / case / own) is decided by ProcessesService, the case by the global gate.
        consumer.apply(JwtMiddleware).forRoutes(ProcessesController);
    }
}
