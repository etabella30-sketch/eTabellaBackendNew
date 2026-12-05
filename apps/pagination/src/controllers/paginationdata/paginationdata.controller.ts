import { Body, Controller, Get, Post, Query, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { PaginationdataService } from '../../services/paginationdata/paginationdata.service';
import { getpaginationReq, getpaginationRes, paginationFileReq, paginationReq, paginationRes, stoppaginationReq } from '../../interfaces/pagination/pagination.interface';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanChangeCaseObject, CaseAccessGateService } from '@app/global/case-access';


@ApiBearerAuth('JWT')
@ApiTags('paginationdata')
@Controller('paginationdata')
export class PaginationdataController {

    constructor(private paginationService: PaginationdataService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService) {

    }


    @Get('getpagination')
    async getPagination(@Query() query: getpaginationReq): Promise<getpaginationRes> {
        return await this.paginationService.getPagination(query);
    }

    @Post('pagination')
    // @UseInterceptors(LogInterceptor)
    // @ApiId(25)
    async generatePagination(@Body() body: paginationReq): Promise<paginationRes> {
        return await this.paginationService.getPaginationData(body);
    }

    @Post('paginationNonPaginated')
    // @UseInterceptors(LogInterceptor)
    // @ApiId(25)
    async genPaginationFile(@Body() body: paginationFileReq): Promise<paginationRes> {
        return await this.paginationService.getNonpaginatedData(body);
    }

    @Post('stoppagination')
    async stopPagination(@Body() body: stoppaginationReq): Promise<paginationRes> {
        // et_pagination_update_progress (isStop) stops the job and clears its documents' pagination flags by nPtaskid
        // alone: the token user (nMasterid, stamped by JwtMiddleware) must be able to change the job's case first. Task 19.
        await assertCanChangeCaseObject(this.gate, this.db, 'paginationTask', body?.nMasterid, body?.nPtaskid,
            { required: 'A pagination job id is required', refused: 'You are not permitted to stop this pagination' });
        return await this.paginationService.stopPaginationData(body);
    }
}


