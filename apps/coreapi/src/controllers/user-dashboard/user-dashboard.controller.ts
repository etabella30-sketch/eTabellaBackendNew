import { Controller, Get, Query, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { UserDashboardService } from '../../services/user-dashboard/user-dashboard.service';
import { activityFeedReq, dashInfoReq, endedCasesReq, userCaseListReq } from '../../interfaces/user-dashboard.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { CallerIsAdmin } from '@app/global/case-access';

@ApiBearerAuth('JWT')
@ApiTags('user-dashboard')
@Controller('user-dashboard')
export class UserDashboardController {

    constructor(private readonly userdashboardService: UserDashboardService){ 
    }


    @Get('caselist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @UseInterceptors(LogInterceptor)
    @ApiId(44)
    async getCaseList(@Query() query: userCaseListReq, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        // Case card plan C1 (b): a case without View case keeps only its greyed card's fields (a super admin: all).
        return await this.userdashboardService.getCaseList(query, isAdmin);
    }


    /** The dashboard's Activity feed across the caller's cases (newest first, paged by cursor). */
    @Get('activity')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getActivity(@Query() query: activityFeedReq): Promise<any> {
        return await this.userdashboardService.getActivity(query);
    }


    /** The cases where the caller's access has ended. Exempt from the access gate (the caller needs it to see why). */
    @Get('endedcases')
    async getEndedCases(@Query() query: endedCasesReq): Promise<any> {
        return await this.userdashboardService.getEndedCases(query);
    }


    @Get('dashinfo')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getDashInfo(@Query() query: dashInfoReq, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        // Task 20: the live-session list keeps only the sessions the token user may see (a platform admin keeps all).
        return await this.userdashboardService.getDashInfo(query, isAdmin);
    }




}
