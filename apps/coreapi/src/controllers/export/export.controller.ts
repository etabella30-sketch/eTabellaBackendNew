import { BadRequestException, Body, Controller, Get, LoggerService, Post, Query, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { ExportDataReq, ExportDeleteReq, FileDataReq, FileListResponce } from '../../interfaces/export.interface';
import { ExportService } from '../../services/export/export.service';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanReadCaseObjects, CaseAccessGateService } from '@app/global/case-access';
import { pgArrayIdList, CaseAccessSessionRoute } from '@app/permissions';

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


    @Get('getexportdata')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getExportdata(@Query() query: ExportDataReq): Promise<any> {
        return await this.exportFileService.getExportdata(query);
    }



    @Post('clearall')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getclearAll(@Body() body: ExportDataReq): Promise<any> {
        return await this.exportFileService.getclearAll(body);
    }

    @Post('deleteexport')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async delete(@Body() body: ExportDeleteReq): Promise<any> {
        return await this.exportFileService.delete(body);
    }
}
