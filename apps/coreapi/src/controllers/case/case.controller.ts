import { Body, Controller, ForbiddenException, Get, Post, Query, Req, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { caseAccessAssignedOnly } from '@app/global/case-access';
import { CaseService } from '../../services/case/case.service';
import { CaseCreationResonce, CaseDeleteReq, CaseDeleteRes, CaseDetailReq, CaseDetailResponce, CaseModal, NotificationDelete, NotificationReq } from '../../interfaces/case.interface';
import { ApiBearerAuth, ApiBody, ApiTags } from '@nestjs/swagger';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { CaseAccessSessionRoute } from '@app/permissions';

@ApiBearerAuth('JWT')
@ApiTags('Case')
@Controller('case')
export class CaseController {
    constructor(private readonly caseService: CaseService) {
    }



    @Post('casebuilder')
    async casebuilder(@Body() body: CaseModal): Promise<CaseCreationResonce> {
        return await this.caseService.casebuilder(body);
    }

    @Get('casedetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    @UseInterceptors(LogInterceptor)
    @ApiId(9)
    async getCaseDetail(@Query() query: CaseDetailReq): Promise<CaseDetailResponce> {
        return await this.caseService.getCaseDetail(query);
    }


    @Get('caseinfo')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'RT page header: a person with no active team row who is assigned to a session of the case gets nCaseid / cCasename / cCaseno only (Task 31 fix round 1, I4)')
    async getCaseinfo(@Query() query: CaseDetailReq, @Req() req?: unknown): Promise<CaseDetailResponce> {
        const assignedOnly = caseAccessAssignedOnly(req);
        // Case card plan C1 (b), 2026-12-11: the case record needs View case on for the caller (a super admin always).
        // The session assignee without a team row keeps the header fields below and is not asked.
        if (!assignedOnly && (req as any)?.isAdmin !== true
            && !(await this.caseService.viewCaseOn(query?.nCaseid, (query as any)?.nMasterid))) {
            throw new ForbiddenException({
                message: 'You do not have permission to view this case.', cCode: 'permission_denied', cKey: 'case.view_case',
            });
        }
        const row: any = await this.caseService.getCaseDetail(query);
        // Task 31 fix round 1 (I4): an assignee without a team row gets the RT page header fields, nothing else.
        if (!assignedOnly || !row || row.msg === -1) return row;
        const out: any = { nCaseid: row.nCaseid, cCasename: row.cCasename, cCaseno: row.cCaseno };
        return ('msg' in row ? { msg: row.msg, ...out } : out) as CaseDetailResponce;
    }

    @Post('casedelete')
    async deleteCase(@Body() body: CaseDeleteReq): Promise<CaseDeleteRes> {
        return await this.caseService.deleteCase(body);
    }




    @Get('notifications')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getNotificationList(@Query() query: NotificationReq): Promise<CaseDetailResponce> {
        return await this.caseService.getNotification(query);
    }

    @Get('syncnotifications')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async syncNotificationList(@Query() query: NotificationReq): Promise<CaseDetailResponce> {
        return await this.caseService.syncNotification(query);
    }

    @Post('notification/delete')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async clearAllNotitfiactions(@Body() body: NotificationDelete): Promise<any> {
        return await this.caseService.clearAllNotitfiactions(body);
    }


}
