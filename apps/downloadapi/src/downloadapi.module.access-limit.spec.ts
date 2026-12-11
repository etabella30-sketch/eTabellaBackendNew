import 'reflect-metadata';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { DownloadapiModule } from './downloadapi.module';

describe('DownloadapiModule case access wiring', () => {
  const providers: any[] = Reflect.getMetadata('providers', DownloadapiModule);
  const interceptors = providers.filter((p) => p?.provide === APP_INTERCEPTOR).map((p) => p.useClass);

  it('provides the access interceptor', () => {
    expect(interceptors).toEqual([CaseAccessInterceptor]);
  });

  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', DownloadapiModule)).toContain(CaseAccessModule);
  });
});
