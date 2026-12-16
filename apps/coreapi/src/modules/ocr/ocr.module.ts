import { MiddlewareConsumer, Module, NestModule, RequestMethod } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { OcrController } from '../../controllers/ocr/ocr.controller';
import { OcrService } from '../../services/ocr/ocr.service';
import { OcrKeyMiddleware } from './ocr-key.middleware';

/** OCR Phase 2 (plan qa-reports/ocr-cpu-2026-12-16/PHASE2.md): start OCR runs and read their progress. */
@Module({
    imports: [SharedModule],
    controllers: [OcrController],
    providers: [OcrService],
})
export class OcrModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        // Every route signed in; counting, starting and controlling also need the Case Admin and "Run OCR" (super admin
        // goes through). Pause all is checked in OcrService (super admin only). Reads follow Admin > Processes.
        consumer.apply(JwtMiddleware).forRoutes(OcrController);
        consumer.apply(OcrKeyMiddleware).forRoutes(
            { path: 'ocr/scope', method: RequestMethod.POST },
            { path: 'ocr/start', method: RequestMethod.POST },
            { path: 'ocr/control', method: RequestMethod.POST },
        );
    }
}
