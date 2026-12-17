import 'reflect-metadata';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { DownloadModule } from './download.module';

// The helpers in auth/*-access.ts (download, export) and the interceptor ask CaseAccessGateService from CaseAccessModule.
describe('DownloadModule case access wiring', () => {
  const providers: any[] = Reflect.getMetadata('providers', DownloadModule);
  const interceptors = providers.filter((p) => p?.provide === APP_INTERCEPTOR).map((p) => p.useClass);

  it('provides the access interceptor', () => {
    expect(interceptors).toEqual([CaseAccessInterceptor]);
  });

  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', DownloadModule)).toContain(CaseAccessModule);
  });
});
