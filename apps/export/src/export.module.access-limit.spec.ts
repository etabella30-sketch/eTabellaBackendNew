import 'reflect-metadata';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { CaseAccessInterceptor, CaseAccessModule } from '@app/global/case-access';
import { ExportModule } from './export.module';

// The helpers in auth/*-access.ts (download, export) and the interceptor ask CaseAccessGateService from CaseAccessModule.
describe('ExportModule case access wiring', () => {
  const providers: any[] = Reflect.getMetadata('providers', ExportModule);
  const interceptors = providers.filter((p) => p?.provide === APP_INTERCEPTOR).map((p) => p.useClass);

  it('provides the access interceptor', () => {
    expect(interceptors).toEqual([CaseAccessInterceptor]);
  });

  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', ExportModule)).toContain(CaseAccessModule);
  });
});
