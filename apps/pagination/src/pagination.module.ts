import { Module } from '@nestjs/common';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { PaginationController } from './pagination.controller';
import { PaginationService } from './pagination.service';
import { GlobalModule } from '@app/global';
import { PaginationdataService } from './services/paginationdata/paginationdata.service';
import { PaginationdataModule } from './modules/paginationdata/paginationdata.module';
import { DbService } from '@app/global/db/pg/db.service';
import { QueryBuilderService } from '@app/global/db/pg/query-builder.service';
import { UtilityService } from './utility/utility.service';
import { LogService } from '@app/global/utility/log/log.service';
import { WinstonConfigModule } from '@app/global/modules/winston.module';
import { KafkaModule } from '@app/global/modules/kafka.module';

@Module({
  imports: [GlobalModule, PaginationdataModule,
    // Per-case access limit: the cached gate CaseAccessInterceptor asks (inert unless CASE_ACCESS_ENFORCE is 'true').
    CaseAccessModule,
    // KafkaSharedModule,

    KafkaModule.register('etabella-pagination', 'pagination-group'),
    WinstonConfigModule.forRoot('pagination')
  ],
  controllers: [PaginationController],
  providers: [PaginationService, { provide: APP_INTERCEPTOR, useClass: CaseAccessInterceptor }],
})
export class PaginationModule { }
