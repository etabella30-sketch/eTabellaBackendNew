import 'reflect-metadata';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { HyperlinkModule } from './hyperlink.module';

describe('HyperlinkModule case access wiring', () => {
  const providers: any[] = Reflect.getMetadata('providers', HyperlinkModule);
  const interceptors = providers.filter((p) => p?.provide === APP_INTERCEPTOR).map((p) => p.useClass);

  it('provides the access interceptor', () => {
    expect(interceptors).toEqual([CaseAccessInterceptor]);
  });

  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', HyperlinkModule)).toContain(CaseAccessModule);
  });
});
