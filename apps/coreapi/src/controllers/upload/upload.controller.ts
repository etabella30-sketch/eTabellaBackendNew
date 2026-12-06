import { BadRequestException, Body, Controller, Get, Post, Query, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { UploadService } from '../../services/upload/upload.service';
import { bundleDetailMDL, caseDetailMDL, checkDuplicacyMDL, clearCompleteMDL, ocrdataMDL, replaceMDL, sectionDetailMDL, uploadDetailMDL, uploadLogMDL, uploadSummaryMDL } from '../../interfaces/upload.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanChangeCaseObject, assertCanReadCaseObjects, CaseAccessGateService } from '@app/global/case-access';
import { isObjectId, CaseAccessSessionRoute } from '@app/permissions';


@ApiBearerAuth('JWT')
@ApiTags('upload')
@Controller('upload')
export class UploadController {

    constructor(private readonly uploadService: UploadService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService) {

    }
    @Get('casedetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCaseDetail(@Query() query: caseDetailMDL): Promise<any> {
        return await this.uploadService.caseDetail(query);
    }



    @Get('sectiondetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getSectionDetail(@Query() query: sectionDetailMDL): Promise<any> {
        return await this.uploadService.sectionDetail(query);
    }


    @Get('bundle')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCaseList(@Query() query: bundleDetailMDL): Promise<any> {
        return await this.uploadService.bundleDetail(query);
    }


    @Post('uploadlog')
    @UseInterceptors(LogInterceptor)
    @ApiId(51)
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async uploadlog(@Body() body: uploadLogMDL): Promise<any> {
        return { msg: 1 };
    }

    @Post('checkduplicacy')
    async teamdelete(@Body() body: checkDuplicacyMDL): Promise<any> {
        return await this.uploadService.checkForDuplicate(body);
    }


    @Get('uploadsummary')
    @UsePipes(new ValidationPipe({ transform: true }))
    async fetchUploadsummary(@Query() query: uploadSummaryMDL): Promise<any> {
        return await this.uploadService.getUploadSummary(query);
    }

    @Get('uploaddetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getUploadDetail(@Query() query: uploadDetailMDL): Promise<any> {
        return await this.uploadService.getUploadetail(query);
    }



    @Get('uploadfilter')
    async checkUploadedChunks(@Query() query: uploadSummaryMDL): Promise<any> {
        return await this.uploadService.getUploadFiltered(query);
    }



    @Post('replacefile')
    async replaceFIleDetail(@Body() body: replaceMDL): Promise<any> {
        // et_upload_replacefile overwrites the UploadDetail row (and its document's status) by nUDid alone: the token
        // user (nMasterid, stamped by JwtMiddleware) must be able to use the case of the row's upload job first, the
        // upload app's rule (apps/upload/src/auth/upload-access.ts UPLOAD_CASE_ACCESS_SQL). Task 19.
        await assertCanChangeCaseObject(this.gate, this.db, 'uploadRow', body?.nMasterid, body?.nUDid,
            { required: 'An upload file id is required', refused: 'You are not permitted to replace this file' });
        return await this.uploadService.replaceFIleDetail(body);
    }


    @Post('clear-completed')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async clearcomplete(@Body() body: clearCompleteMDL): Promise<any> {
        return await this.uploadService.clearCompleted(body);
    }

    @Get('ocrdata')
    async ocrdata(@Query() body: ocrdataMDL): Promise<any> {
        // Task 20: public.et_ocr_data answers the OCR log of the upload row nUDid (documents, file names, status) by the
        // id alone, in any case. The token user (nMasterid, stamped by JwtMiddleware) must be a platform admin or an
        // active member of the case of the row's upload job (replacefile's rule, CASE_OBJECTS_ACCESS_SQL.uploadRow), and
        // their access to it must not have ended.
        if (!isObjectId(body?.nUDid)) throw new BadRequestException({ msg: -1, value: 'Upload id is required' });
        await assertCanReadCaseObjects(this.gate, this.db, body?.nMasterid, [{ kind: 'uploadRow', ids: [body.nUDid.toLowerCase()] }], 'You are not permitted to read this upload');
        return await this.uploadService.ocrdata(body);
    }

}
