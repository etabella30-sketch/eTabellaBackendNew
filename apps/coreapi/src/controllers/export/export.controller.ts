import { BadRequestException, Body, Controller, Get, LoggerService, Post, Query, ServiceUnavailableException, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { ExportDataReq, ExportDeleteReq, FileDataReq, FileListResponce } from '../../interfaces/export.interface';
import { ExportService } from '../../services/export/export.service';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanReadCaseObjects, CaseAccessGateService } from '@app/global/case-access';
import { pgArrayIdList, CaseAccessSessionRoute } from '@app/permissions';
import { cardNotChecked } from '@app/global/utility/module-permission/card-key-check';
import { EXP, assertExpKeysInScope } from '@app/global/utility/module-permission/exports-keys';
import { assertCanDeleteExportOutput } from './export-output-access';

@ApiBearerAuth('JWT')
@ApiTags('export')
@Controller('export')
export class ExportController {
    // db / gate: Nest injects both (DbService from SharedModule, CaseAccessGateService from CaseAccessModule); the `?`
    // only lets a spec that builds the controller by hand leave them out. Without them the getfiledata gate fails closed.
    constructor(private readonly exportFileService: ExportService,
        private readonly db?: DbService,
        private readonly gate?: CaseAccessGateService) { }
    @Get('getfiledata')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getFiledata(@Query() query: FileDataReq): Promise<FileListResponce[]> {
        // Task 20: public.et_export_files lists the documents jFiles names and every document under the folders jFolders
        // names (Postgres array literals, `{id,id}`), by id alone, in any case. Every folder and document named must be of
        // a case the token user (nMasterid, stamped by JwtMiddleware) may read: a platform admin, or an active member
        // whose access has not ended. Nothing named: the SP answers it as before.
        const folders = pgArrayIdList(query?.jFolders);
        const files = pgArrayIdList(query?.jFiles);
        if (!folders || !files) throw new BadRequestException({ msg: -1, value: 'Folder and document ids are required' });
        if (folders.length || files.length) {
            await assertCanReadCaseObjects(this.gate, this.db, query?.nMasterid,
                [{ kind: 'folder', ids: folders }, { kind: 'document', ids: files }], 'You are not permitted to read these documents');
        }
        return await this.exportFileService.getFiledata(query);
    }


    /**
     * Exports and outputs card keys (front-end plan 2026-12-13, owner D1/D6 (a)) in the case the route reaches: the list
     * Open Outputs; a delete Delete outputs (the stored output's case, finding X2); Delete all, Delete all outputs and
     * Delete outputs. A person with no active team row keeps today's rule; a failed read is 503.
     */
    private async assertKeys(nMasterid: unknown, nCaseid: unknown, keys: readonly string[]): Promise<void> {
        if (!this.db) throw new ServiceUnavailableException(cardNotChecked().body);
        await assertExpKeysInScope(this.db, nMasterid, { bAdmin: false, nCaseids: typeof nCaseid === 'string' ? [nCaseid] : [] }, keys);
    }

    @Get('getexportdata')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getExportdata(@Query() query: ExportDataReq): Promise<any> {
        await this.assertKeys(query.nMasterid, query.nCaseid, [EXP.OPEN]);
        return await this.exportFileService.getExportdata(query);
    }



    @Post('clearall')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getclearAll(@Body() body: ExportDataReq): Promise<any> {
        await this.assertKeys(body.nMasterid, body.nCaseid, [EXP.DELETE_ALL, EXP.DELETE]);
        return await this.exportFileService.getclearAll(body);
    }

    @Post('deleteexport')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async delete(@Body() body: ExportDeleteReq): Promise<any> {
        // et_export_delete_file deletes by id alone: only the caller's own output, stored in the case named (X2).
        if (!this.db) throw new ServiceUnavailableException(cardNotChecked().body);
        const scope = await assertCanDeleteExportOutput(this.db, body.nMasterid, body);
        if (scope) await assertExpKeysInScope(this.db, body.nMasterid, scope, [EXP.DELETE]);
        return await this.exportFileService.delete(body);
    }
}
