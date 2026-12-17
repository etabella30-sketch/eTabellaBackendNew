import { Body, Controller, Get, Post, Query, Res, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { ExportFileService } from '../../services/export-file/export-file.service';
import { DownloadpathReq, ExportDataReq, ExportFilewithAnnot, ExportProcess, ExportResponse, FileDataReq, FileListResponce, RetryExport } from '../../inerfaces/export.interface';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCaseAccess, assertCaseWithinLimit } from 'apps/download/src/auth/download-access';
import { CallerIsAdmin, CaseAccessGateService } from '@app/global/case-access';
import { assertExportAllowed } from '@app/global/utility/module-permission/module-permission';
import { assertCanRerunExport, assertExportFilesInCase, assertExportRerunWithinLimit } from '../../auth/export-access';
import { EXP, assertExpKeysInScope } from '@app/global/utility/module-permission/exports-keys';

// Every route here runs behind JwtMiddleware (export.module.ts), which puts the caller's id in
// nMasterid. The export's case (ExportMaster.nCaseid) is what GET /download checks later, so an
// export may only be made of the caller's case and of documents in it, and only its creator may
// re-run it. Exports and outputs card keys (owner D1/D3 (a)), after Export / Download in the same case: a new export ->
// Export PDFs with marks; a re-run -> Regenerate outputs and Export PDFs with marks (it renders the caller's marks afresh).
@ApiBearerAuth('JWT')
@ApiTags('export')
@Controller('export-file')
export class ExportFileController {

    constructor(private readonly exportFileService: ExportFileService, private readonly db: DbService,
        private readonly gate: CaseAccessGateService) { }


    @Get('startexportfile')
    @UsePipes(new ValidationPipe({ transform: true }))
    async startExportfile(@Query() query: ExportProcess, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        const edScope = await assertCanRerunExport(this.db, query.nMasterid, query.nExportid);
        await assertExportRerunWithinLimit(this.gate, this.db, query.nMasterid, query.nExportid, isAdmin);
        // Export / Download (ED) last: after membership and the access limit.
        await assertExportAllowed(this.db, query.nMasterid, edScope);
        await assertExpKeysInScope(this.db, query.nMasterid, edScope, [EXP.REGENERATE, EXP.MARKED_PDF]);
        return await this.exportFileService.startExportProcess(query);
    }





    @Post('exportwithannot')
    @UsePipes(new ValidationPipe({ transform: true }))
    async exportWithannot(@Body() body: ExportFilewithAnnot, @CallerIsAdmin() isAdmin?: boolean): Promise<ExportResponse> {
        // et_export_insert_data_1 stores the client's nCaseid as the export's case and takes jFiles by
        // id from any case: without these a member of one case could export (then download) another's.
        const edScope = await assertCaseAccess(this.db, body.nMasterid, body.nCaseid);
        await assertExportFilesInCase(this.db, body.nCaseid, body.jFiles);
        await assertCaseWithinLimit(this.gate, this.db, body.nMasterid, body.nCaseid, isAdmin);
        // Export / Download (ED) last: after membership and the access limit.
        await assertExportAllowed(this.db, body.nMasterid, edScope);
        await assertExpKeysInScope(this.db, body.nMasterid, edScope, [EXP.MARKED_PDF]);
        let res: ExportResponse = await this.exportFileService.exportWithannot(body);
        try {
            this.exportFileService.startExportProcess({ nExportid: res.nExportid, nMasterid: body.nMasterid });
        } catch (e) {
            console.log(e);
        }
        return { msg: 1, value: 'Export in Process', nExportid: res.nExportid };
    }


    @Post('retryexport')
    @UsePipes(new ValidationPipe({ transform: true }))
    async retryExport(@Body() body: RetryExport, @CallerIsAdmin() isAdmin?: boolean): Promise<ExportResponse> {
        const edScope = await assertCanRerunExport(this.db, body.nMasterid, body.nExportid);
        await assertExportRerunWithinLimit(this.gate, this.db, body.nMasterid, body.nExportid, isAdmin);
        // Export / Download (ED) last: after membership and the access limit.
        await assertExportAllowed(this.db, body.nMasterid, edScope);
        await assertExpKeysInScope(this.db, body.nMasterid, edScope, [EXP.REGENERATE, EXP.MARKED_PDF]);
        try {
            this.exportFileService.startExportProcess({ bIsRetry: true, nExportid: body.nExportid, nMasterid: body.nMasterid });
        } catch (e) {
            console.log(e);
            return { msg: -1, value: e.message, nExportid: body.nExportid };
        }
        return { msg: 1, value: 'Export in Process', nExportid: body.nExportid };
    }

}
