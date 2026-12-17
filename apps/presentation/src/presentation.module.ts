import { Module } from '@nestjs/common';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { PresentationController } from './presentation.controller';
import { PresentationService } from './presentation.service';
import { GlobalModule } from '@app/global';
import { SetupModule } from './modules/setup/setup.module';
import { PresentModule } from './modules/present/present.module';

@Module({
  imports: [GlobalModule, CaseAccessModule, SetupModule, PresentModule],
  controllers: [PresentationController],
  providers: [PresentationService, { provide: APP_INTERCEPTOR, useClass: CaseAccessInterceptor }],
})
export class PresentationModule { }
