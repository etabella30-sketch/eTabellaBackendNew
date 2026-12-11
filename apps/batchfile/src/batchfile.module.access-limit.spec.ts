import 'reflect-metadata';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { BatchfileModule } from './batchfile.module';

describe('BatchfileModule case access wiring', () => {
  const providers: any[] = Reflect.getMetadata('providers', BatchfileModule);
  const interceptors = providers.filter((p) => p?.provide === APP_INTERCEPTOR).map((p) => p.useClass);

  it('provides the access interceptor', () => {
    expect(interceptors).toEqual([CaseAccessInterceptor]);
  });

  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', BatchfileModule)).toContain(CaseAccessModule);
  });
});
