import { BadRequestException, Body, Controller, Get, Post, Query, Res, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { BatchService } from '../../services/batch/batch.service';
import { batchColumnReq, batchDwdpathReq, batchLogDetailReq, batchLogReq, batchLogRes, batchUploadReq, batchdownloadReq, batchdownloadRes } from '../../interfaces/batch.interface';
import { query } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanReadCaseObjects, CaseAccessGateService } from '@app/global/case-access';
import { isObjectId } from '@app/permissions';

@ApiBearerAuth('JWT')
@ApiTags('batchfile')
@Controller('batch')
export class BatchController {
    // db / gate: Nest injects both (DbService from the authapi SharedModule, CaseAccessGateService from CaseAccessModule,
    // which BatchModule imports); the `?` only lets a spec that builds the controller by hand leave them out. Without
    // them the getbatchlogdetail gate fails closed.
    constructor(private batchService: BatchService,
        private readonly db?: DbService,
        private readonly gate?: CaseAccessGateService) {

    }

    @Get('filecolumns')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getFilecolumn(@Query() query: batchColumnReq): Promise<batchdownloadRes> {
        return await this.batchService.getFilecolumn(query);
    }

    @Get('download')
    async downloadFile(@Query() query: batchDwdpathReq, @Res() res: Response) {
        return await this.batchService.downloadFile(query, res);

    }



    @Get('uploadedfilecols')
    async getUploadedFileCols(@Query() query: batchDwdpathReq): Promise<batchdownloadRes> {
        console.log('\n\n\n\n uploadedfilecols', query)
        return await this.batchService.getUploadedFileCols(query);
    }


    @Post('getbatchfile')
    async generateBatchfile(@Body() body: batchdownloadReq): Promise<batchdownloadRes> {
        return await this.batchService.getfiledata(body);
    }


    @Post('uploadbatchfile')
    async uploadBatchfile(@Body() body: batchUploadReq): Promise<batchdownloadRes> {
        return await this.batchService.uploadfiledata(body);
    }


    @Get('getbatchlog')
    async getBatchlog(@Query() query: batchLogReq): Promise<batchLogRes> {
        return await this.batchService.getBatchlog(query);
    }


    @Get('getbatchlogdetail')
    async getBatchlogDetail(@Query() query: batchLogDetailReq): Promise<any> {
        // Task 20: public.et_batchfile_log_detail answers the batch log's rows (documents, changed columns) by nBlogid
        // alone, in any case. The token user (nMasterid, stamped by JwtMiddleware) must be a platform admin or an active
        // member of the log's case (Batchlog.nCaseid, CASE_OBJECTS_ACCESS_SQL.batchLog), access not ended.
        if (!isObjectId(query?.nBlogid)) throw new BadRequestException({ msg: -1, value: 'A batch log id is required' });
        await assertCanReadCaseObjects(this.gate, this.db, query?.nMasterid, [{ kind: 'batchLog', ids: [query.nBlogid.toLowerCase()] }], 'You are not permitted to read this batch log');
        return await this.batchService.getBatchlogDetail(query);
    }





}
