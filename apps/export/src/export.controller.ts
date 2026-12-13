import { Controller, Get, Query, Res } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { ExportService } from './export.service';
import { DownloadpathReq } from './inerfaces/export.interface';
import { assertCanReadExport, assertExportKeyWithinLimit } from './auth/export-access';
import { CallerIsAdmin, CaseAccessGateService } from '@app/global/case-access';
import { assertExportAllowed } from '@app/global/utility/module-permission/module-permission';
import { EXP, assertExpKeysInScope } from '@app/global/utility/module-permission/exports-keys';

// GET /download runs behind DownloadAuthMiddleware (export.module.ts), which puts the caller's id in
// query.nMasterid; the file is only opened once assertCanReadExport allows it (the export's creator or a global admin,
// owner D9 (a)), Export / Download and the Download outputs key (Exports and outputs card) allow it in one of its cases.
@Controller()
export class ExportController {
  constructor(private readonly exportService: ExportService, private readonly db: DbService,
    private readonly gate: CaseAccessGateService) { }

  // @Get()
  // getHello(): string {
  //   return this.exportService.getHello();
  // }

  @Get('download')
  async downloadFile(@Query() query: DownloadpathReq, @Res() res: Response, @CallerIsAdmin() isAdmin?: boolean) {
    console.log('downloadFile', query);
    const edScope = await assertCanReadExport(this.db, query.nMasterid, query.cPath);
    await assertExportKeyWithinLimit(this.gate, this.db, query.nMasterid, query.cPath, isAdmin);
    // Export / Download (ED) last: after membership and the access limit.
    await assertExportAllowed(this.db, query.nMasterid, edScope);
    await assertExpKeysInScope(this.db, query.nMasterid, edScope, [EXP.DOWNLOAD]);
    return await this.exportService.downloadFile(query, res);
  }
}
