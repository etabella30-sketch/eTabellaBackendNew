import { Body, Controller, Get, Post, Query, Req, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { PaginationdataService } from '../../services/paginationdata/paginationdata.service';
import { getpaginationReq, getpaginationRes, paginationFileReq, paginationReq, paginationRes, paginationSectionReq, stoppaginationReq } from '../../interfaces/pagination/pagination.interface';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCaseAdminOfCaseObject, CaseAccessGateService } from '@app/global/case-access';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { DOCS_SERVICE_KEYS, assertCaseKeys } from '@app/global/utility/module-permission/case-keys';
import { LogService } from '@app/global/utility/log/log.service';

/**
 * Task 21: the audit entry of a stop goes to UserLog through log_insert under LogCategory 25 "Pagitaton" (et_log_user),
 * the pagination route's own category (see the commented @ApiId(25) below); no "pagination stopped" category exists and
 * adding one would be a data migration. cRemark tells a stop from the old start-request entries.
 */
export const PAGINATION_LOG_CATEGORY = 25;
export const PAGINATION_STOP_REMARK = 'Pagination stopped';

@ApiBearerAuth('JWT')
@ApiTags('paginationdata')
@Controller('paginationdata')
export class PaginationdataController {
    private readonly logApp = 'pagination';

    constructor(private paginationService: PaginationdataService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService,
        private readonly eventLog: EventLogService,
        private readonly logService: LogService) {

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

    /** Admin > Case > Documents, Pagination > Whole section: every PDF of the section with the dialog's settings. */
    @Post('paginationSection')
    async paginateSection(@Body() body: paginationSectionReq): Promise<paginationRes> {
        return await this.paginationService.getSectionData(body);
    }

    @Post('stoppagination')
    async stopPagination(@Body() body: stoppaginationReq, @Req() req?: unknown): Promise<paginationRes> {
        // et_pagination_update_progress (isStop) stops the job and clears its documents' pagination flags by nPtaskid
        // alone, and the job is shared by the whole case. Task 21 (owner 2026-12-05): the token user (nMasterid, stamped
        // by JwtMiddleware) must be a platform admin or a Case Admin of the job's case (active row, access not ended);
        // an ordinary member is refused. Task 19's member rule before it.
        const nCaseid = await assertCaseAdminOfCaseObject(this.gate, this.db, 'paginationTask', body?.nMasterid, body?.nPtaskid,
            { required: 'A pagination job id is required', refused: 'You are not permitted to stop this pagination' });
        // Documents card S2 (owner D4 (a)): a Case Admin also needs View case and Stop pagination on in the job's case.
        if ((req as Record<string, unknown> | undefined)?.['isAdmin'] !== true) {
            await assertCaseKeys(this.db, nCaseid, body?.nMasterid, [DOCS_SERVICE_KEYS.STOP_PAGINATION]);
        }
        const result = await this.paginationService.stopPaginationData(body);
        if (result?.msg === 1) await this.recordStop(body.nMasterid, body.nPtaskid, nCaseid);
        return result;
    }

    /**
     * Audit entry of a stop the route has carried out (Task 21): who (the token user), when, which job, which case
     * (the server-resolved one). Written after the stop; a failed write is logged and the stop is still answered as
     * done, as LogInterceptor and PaginateService.insertLog treat a failed log write.
     */
    private async recordStop(nMasterid: string, nPtaskid: string, nCaseid: string | null): Promise<void> {
        const job = String(nPtaskid).toLowerCase();
        try {
            const res: any = await this.eventLog.insertLog({
                nLCatid: PAGINATION_LOG_CATEGORY,
                nMasterid,
                cRemark: PAGINATION_STOP_REMARK,
                jData: { nPtaskid: job, nCaseid, dStopDt: new Date().toISOString() },
            });
            if (res?.msg === -1) throw new Error(String(res?.error ?? res?.value ?? 'log_insert failed'));
        } catch (error) {
            this.logService.error(`Pagination stop audit entry not written (job ${job}, case ${nCaseid}, user ${nMasterid}): ${(error as Error)?.message ?? error}`, this.logApp);
        }
    }
}


