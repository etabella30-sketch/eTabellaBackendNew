import 'reflect-metadata';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseSaveTransactionInterceptor } from '@app/global/interceptor/case-save-transaction.interceptor';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { RealtimeServerModule } from './realtime-server.module';

describe('RealtimeServerModule case access wiring', () => {
  const providers: any[] = Reflect.getMetadata('providers', RealtimeServerModule);
  const interceptors = providers.filter((p) => p?.provide === APP_INTERCEPTOR).map((p) => p.useClass);

  it('provides both interceptors, the access check first so no transaction opens for a refused request', () => {
    expect(interceptors).toEqual([CaseAccessInterceptor, CaseSaveTransactionInterceptor]);
  });

  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', RealtimeServerModule)).toContain(CaseAccessModule);
  });
});
