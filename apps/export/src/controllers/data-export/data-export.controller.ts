import { Body, Controller, Get, Post, Query } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { DataExportService } from '../../services/data-export/data-export.service';
import { DataExportReq, DataExportUrlReq, DataExportListReq } from '../../DTOs/data-export.dto';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCaseAccess, assertCaseWithinLimit } from 'apps/download/src/auth/download-access';
import { CallerIsAdmin, CaseAccessGateService } from '@app/global/case-access';
import { assertExportAllowed } from '@app/global/utility/module-permission/module-permission';
import { assertCanReadDataExport, assertCanRerunDataExport, assertDataExportWithinLimit } from '../../auth/export-access';
import { CaseAccessSessionRoute } from '@app/permissions';

/**
 * Case-data export endpoints (Outputs page "Export Data" card).
 *   POST data/export  -> queue a report job, returns { nExportid }
 *   GET  data/url     -> fresh short-TTL presigned download URL
 *   GET  data/list    -> the caller's data-exports for a case
 */
@ApiBearerAuth('JWT')
@ApiTags('data-export')
@Controller('data')
export class DataExportController {
  constructor(private readonly service: DataExportService, private readonly db: DbService,
    private readonly gate: CaseAccessGateService) {}

  @Post('export')
  async export(@Body() body: DataExportReq, @CallerIsAdmin() isAdmin?: boolean): Promise<{ msg: number; nExportid?: string; error?: any }> {
    // Some report sources (case_doclinks, the transcript index) read the case by nCaseid alone, and
    // the caller then owns the file: only a member (or a global admin) may export a case.
    const edScope = await assertCaseAccess(this.db, body.nMasterid, body.nCaseid);
    await assertCaseWithinLimit(this.gate, this.db, body.nMasterid, body.nCaseid, isAdmin);
    // Export / Download (ED) last: after membership and the access limit.
    await assertExportAllowed(this.db, body.nMasterid, edScope);
    return this.service.createExport(body);
  }

  @Post('regenerate')
  async regenerate(@Body() body: DataExportUrlReq, @CallerIsAdmin() isAdmin?: boolean): Promise<{ msg: number; nExportid?: string; error?: any }> {
    // The re-run reads the case afresh: only its creator, and only while still a member (or an admin).
    const edScope = await assertCanRerunDataExport(this.db, body.nMasterid, body.nExportid);
    await assertDataExportWithinLimit(this.gate, this.db, body.nMasterid, body.nExportid, isAdmin);
    // Export / Download (ED) last: after membership and the access limit.
    await assertExportAllowed(this.db, body.nMasterid, edScope);
    return this.service.regenerate(body);
  }

  @Get('url')
  async url(@Query() query: DataExportUrlReq, @CallerIsAdmin() isAdmin?: boolean): Promise<{ cUrl: string }> {
    // A URL is an export: only a member of the export's case (or an admin), and only with Export / Download allowed.
    const edScope = await assertCanReadDataExport(this.db, query.nMasterid, query.nExportid);
    await assertDataExportWithinLimit(this.gate, this.db, query.nMasterid, query.nExportid, isAdmin);
    // Export / Download (ED) last: after membership and the access limit.
    await assertExportAllowed(this.db, query.nMasterid, edScope);
    return this.service.getUrl(query);
  }

  @Post('delete')
  @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
  async delete(@Body() body: DataExportUrlReq, @CallerIsAdmin() isAdmin?: boolean): Promise<{ msg: number }> {
    await assertDataExportWithinLimit(this.gate, this.db, body.nMasterid, body.nExportid, isAdmin);
    return this.service.deleteExport(body);
  }

  @Get('list')
  @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
  async list(@Query() query: DataExportListReq, @CallerIsAdmin() isAdmin?: boolean): Promise<any[]> {
    await assertCaseWithinLimit(this.gate, this.db, query.nMasterid, query.nCaseid, isAdmin);
    return this.service.list(query);
  }
}
