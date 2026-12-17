import 'reflect-metadata';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseSaveTransactionInterceptor } from '@app/global/interceptor/case-save-transaction.interceptor';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { CoreapiModule } from './coreapi.module';

describe('CoreapiModule case access wiring', () => {
  const providers: any[] = Reflect.getMetadata('providers', CoreapiModule);
  const interceptors = providers.filter((p) => p?.provide === APP_INTERCEPTOR).map((p) => p.useClass);

  it('provides both interceptors, the access check first so no transaction opens for a refused request', () => {
    expect(interceptors).toEqual([CaseAccessInterceptor, CaseSaveTransactionInterceptor]);
  });

  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', CoreapiModule)).toContain(CaseAccessModule);
  });
});
