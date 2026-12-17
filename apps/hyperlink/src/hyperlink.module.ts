import { MiddlewareConsumer, Module, NestModule, RequestMethod } from '@nestjs/common';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { HyperlinkController } from './hyperlink.controller';
import { HyperlinkService } from './hyperlink.service';
import { GlobalModule } from '@app/global';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { ConfigModule, ConfigService } from '@nestjs/config';
import { QueryBuilderService } from '@app/global/db/pg/query-builder.service';
import { DbService } from '@app/global/db/pg/db.service';
import { WinstonConfigModule } from '@app/global/modules/winston.module';
import { RedisModule, getRedisConnectionToken } from '@nestjs-modules/ioredis';
import { AUTOLINK_LOCK, AUTOLINK_QUEUE, AutolinkService } from './autolink/autolink.service';
import { AutolinkProcessor } from './autolink/autolink.processor';
import { SectionLock } from './autolink/autolink-lock';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { HyperlinkKeyMiddleware } from './hyperlink-key.middleware';
import { GeneratehyperlinkService } from './services/generatehyperlink/generatehyperlink.service';
import { BullModule } from '@nestjs/bull';
import { HyperlinksearchService } from './services/hyperlinksearch/hyperlinksearch.service';
import { LogService } from '@app/global/utility/log/log.service';
import { UtilityService } from './services/utility/utility.service';
import { ClientsModule, Transport } from '@nestjs/microservices';
import { KafkaGlobalService } from '@app/global/utility/kafka/kafka.shared.service';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { KafkaModule } from '@app/global/modules/kafka.module';

@Module({
  imports: [
    GlobalModule,
    // Per-case access limit: the cached gate CaseAccessInterceptor asks (inert unless CASE_ACCESS_ENFORCE is 'true').
    CaseAccessModule,
    KafkaModule.register('etabella-hyperlink', 'hyperlink-group'),
   /* ClientsModule.registerAsync([
      {
        name: 'KAFKA_SERVICE',
        imports: [ConfigModule], // Import ConfigModule to use ConfigService
        inject: [ConfigService], // Inject ConfigService
        useFactory: (configService: ConfigService) => ({
          transport: Transport.KAFKA,
          // options: {
          //   client: {
          //     brokers: [configService.get('KAFKA_HOST') || 'localhost:9092'], // Use environment variable
          //   },
          //   // consumer: {
          //   //   groupId: configService.get('KAFKA_GROUP_ID') || 'default-group', // Use environment variable
          //   // },
          // },
          options: {
            client: {
              brokers: [configService.get('KAFKA_HOST') || 'localhost:9092'], // Use environment variable
            },
            consumer: {
              groupId: 'hyperlink-group',
            },
            producer: {
              allowAutoTopicCreation: true,
              retry: {
                initialRetryTime: 300,
                retries: 10,
              },
            },
          }
        }),
      },
    ]),*/
    // KafkaSharedModule,
    RedisModule.forRootAsync({
      inject: [ConfigService],
      useFactory: async (config: ConfigService) => ({
        type: 'single',
        url: config.get('REDIS_URL'),
      }),
    }),
    BullModule.forRootAsync({
      imports: [ConfigModule],
      inject: [ConfigService],
      useFactory: async (config: ConfigService) => ({
        redis: {
          port: Number(config.get('REDIS_PORT')),
          host: config.get('REDIS_IP'),
          password: config.get('REDIS_PASSWORD'),
        }, //as RedisOptions
      }),
    }),
    BullModule.registerQueue({
      name: 'hyperlink-queue',
      defaultJobOptions: {
        removeOnComplete: true,
        removeOnFail: true,
      },
      limiter: {
        max: 1000, // Maximum number of jobs to keep in Redis
        duration: 60000, // Time window in milliseconds (e.g., 1 minute)
      },
    }),
    BullModule.registerQueue({
      name: 'hyperlink-index-queue',
      defaultJobOptions: {
        removeOnComplete: true,
        removeOnFail: true,
      },
      limiter: {
        max: 1000, // Maximum number of jobs to keep in Redis
        duration: 60000, // Time window in milliseconds (e.g., 1 minute)
      },
    }),
    // Auto hyperlink v2 (plan auto-hyperlink-2026-12-15, phase B). The 2.0 queues above are kept registered so that
    // jobs left in them are not lost, but nothing processes them any more (their code passed the storage secret on
    // the command line).
    BullModule.registerQueue({
      name: AUTOLINK_QUEUE,
      defaultJobOptions: { removeOnComplete: true, removeOnFail: true },
    }),
    WinstonConfigModule.forRoot('hyperlink')],
  controllers: [HyperlinkController],
  providers: [HyperlinkService, { provide: APP_INTERCEPTOR, useClass: CaseAccessInterceptor }, DbService, QueryBuilderService, ConfigService, RedisDbService, GeneratehyperlinkService, HyperlinksearchService,LogService,UtilityService,KafkaGlobalService, EventLogService,
    AutolinkService, AutolinkProcessor,
    { provide: AUTOLINK_LOCK, useFactory: (redis) => new SectionLock(redis), inject: [getRedisConnectionToken()] }],
})
export class HyperlinkModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer
      .apply(JwtMiddleware)
      .forRoutes(HyperlinkController);
    // Documents card S2 (owner D4 (a)): a job needs a Case Admin of its one case with View case and Auto hyperlink.
    consumer
      .apply(HyperlinkKeyMiddleware)
      .forRoutes(
        { path: 'starthyperlink', method: RequestMethod.POST },
        { path: 'indexhyperlink', method: RequestMethod.POST },
        { path: 'deephyperlink', method: RequestMethod.POST },
        { path: 'autolink/start', method: RequestMethod.POST },
      );
  }
}
