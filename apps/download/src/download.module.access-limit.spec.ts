import 'reflect-metadata';
import { CaseAccessModule } from '@app/global/case-access';
import { DownloadModule } from './download.module';

// The helpers in auth/*-access.ts ask CaseAccessGateService, which CaseAccessModule provides.
describe('DownloadModule case access wiring', () => {
  it('imports CaseAccessModule', () => {
    expect(Reflect.getMetadata('imports', DownloadModule)).toContain(CaseAccessModule);
  });
});
