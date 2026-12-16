import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { DocDeleteController } from '../../controllers/docdelete/docdelete.controller';
import { DocDeleteService } from '../../services/docdelete/docdelete.service';
import { RedisCacheService } from '../../services/redis-cache/redis-cache/redis-cache.service';
import { DocDeleteKeyMiddleware } from './docdelete-key.middleware';

/** Admin Documents delete (plan FE docs/superpowers/plans/2026-12-16-admin-delete.md). */
@Module({
    imports: [SharedModule],
    controllers: [DocDeleteController],
    providers: [DocDeleteService, RedisCacheService],
})
export class DocDeleteModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        // Both routes signed in, then super admin or Case Admin with View case and "Delete files, folders and sections".
        consumer.apply(JwtMiddleware).forRoutes(DocDeleteController);
        consumer.apply(DocDeleteKeyMiddleware).forRoutes(DocDeleteController);
    }
}
