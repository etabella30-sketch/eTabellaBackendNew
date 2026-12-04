import 'reflect-metadata';
import { CaseAccessModule } from '@app/global/case-access';
import { ExportModule } from './export.module';

// The helpers in auth/*-access.ts ask CaseAccessGateService, which CaseAccessModule provides.
describe('ExportModule case access wiring', () => {
  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', ExportModule)).toContain(CaseAccessModule);
  });
});
