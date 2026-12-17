import 'reflect-metadata';
import { CaseAccessModule } from '@app/global/case-access';
import { UploadModule } from './upload.module';

// The helpers in auth/*-access.ts ask CaseAccessGateService, which CaseAccessModule provides.
describe('UploadModule case access wiring', () => {
  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', UploadModule)).toContain(CaseAccessModule);
  });
});
