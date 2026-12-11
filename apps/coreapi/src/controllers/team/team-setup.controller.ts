/* eslint-disable prettier/prettier */
import { Body, Controller, Get, HttpException, HttpStatus, Query, Post, Req, Res, UseInterceptors } from '@nestjs/common';
import { AccessLimitListReq, AccessLimitSetReq, HighlightPrefsQuery, HighlightPrefsReq, HighlightPrefsRes, UiModeQuery } from '../../interfaces/team-setup.interface';
import { CaseMemberFindReq, CaseMembersBulkAddReq, CaseMembersBulkAddRes, CaseMembersExportReq, CaseMembersExportRes } from '../../interfaces/team-setup.interface';
import { Request, Response } from 'express';
import { TeamSetupService } from '../../services/team/team-setup/team-setup.service';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { TeamBuilderReq, TeamBuilderRes, UserBuilderReq, UserBuilderRes, teamSetup, teamSetupRes,UserDeleteReq,UserDeleteRes, TeamDeleteReq, TeamDeleteRes, UiModeReq, UiModeRes } from '../../interfaces/team-setup.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { ACCESS_LIMIT_AUDITED, ACCESS_LIMIT_FORBIDDEN_REFUSALS } from '../../services/team/team-setup/access-limit-audit';
import { CaseAccessSessionRoute } from '@app/permissions';

type Refusal = { msg: -1; value: string };

/**
 * Case Users Import / Export: a refusal or failure the service throws is answered with its status and its own
 * { msg -1, value } body, set here and not left to HttpErrorFilter (which rewraps the body), as accesslimit does
 * (Task 30 R3). Any other error is thrown on.
 */
async function answerWithStatus<T>(res: Response | undefined, run: () => Promise<T>): Promise<T | Refusal> {
    try {
        return await run();
    } catch (error) {
        const body = error instanceof HttpException ? (error.getResponse() as any) : null;
        if (res && body && Number(body.msg) === -1 && typeof body.value === 'string') {
            res.status((error as HttpException).getStatus());
            return { msg: -1, value: body.value };
        }
        throw error;
    }
}

@ApiBearerAuth('JWT')
@ApiTags('team-setup')
@Controller('team-setup')
export class TeamSetupController {

    constructor(private readonly teamService: TeamSetupService){ 
    }


    @Post('teambuilder')
    async caseBuilder(@Body() body: TeamBuilderReq, @Req() req: Request): Promise<TeamBuilderRes> {
        return await this.teamService.caseBuilder(body, req);
    }


    @Post('teamdelete')
    async teamdelete(@Body() body: TeamDeleteReq, @Req() req: Request): Promise<TeamDeleteRes> {
        return await this.teamService.deleteTeam(body, req);
    }

    @Post('userbuilder')
    async buildUser(@Body() body: UserBuilderReq, @Req() req: Request): Promise<UserBuilderRes> {
        return await this.teamService.userBuilder(body, req);
    }

    /** The signed-in user switches their own Essential / Advanced UI mode.
     *  Logged (LogInterceptor) so "who activated which mode, when" is auditable. */
    @Post('uimode')
    @UseInterceptors(LogInterceptor)
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async setUiMode(@Body() body: UiModeReq): Promise<UiModeRes> {
        return await this.teamService.setUiMode(body);
    }

    @Get('uimode')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getUiMode(@Query() query: UiModeQuery): Promise<UiModeRes> {
        return this.teamService.getUiMode(query);
    }


    /** The signed-in user's own highlight colour preferences for a case (owner 2026-11-23). */
    @Get('highlight-prefs')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getHighlightPrefs(@Query() query: HighlightPrefsQuery): Promise<HighlightPrefsRes> {
        return this.teamService.getHighlightPrefs(query);
    }

    @Post('highlight-prefs')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async setHighlightPrefs(@Body() body: HighlightPrefsReq): Promise<HighlightPrefsRes> {
        return this.teamService.setHighlightPrefs(body);
    }

    /** Who in the case has an access end (CaseAdminMiddleware gates it; a case admin whose own access ended is refused by the SP). */
    @Get('accesslimits')
    async getAccessLimits(@Query() query: AccessLimitListReq): Promise<any> {
        return this.teamService.getAccessLimits(query);
    }

    @Post('accesslimit')
    async setAccessLimit(@Body() body: AccessLimitSetReq, @Req() req?: Request, @Res({ passthrough: true }) res?: Response): Promise<any> {
        const out = await this.teamService.setAccessLimit(body);
        // Task 27 R3: the service wrote the audit entry; AccessLimitAuditMiddleware writes none for this request.
        if (req) (req as any)[ACCESS_LIMIT_AUDITED] = true;
        // Task 30 R3: a refusal of rights is HTTP 403 with the same body ({ msg: -1, value }); set here, not thrown, so
        // HttpErrorFilter does not rewrap the body the screens read.
        if (res && Number(out?.msg) === -1 && ACCESS_LIMIT_FORBIDDEN_REFUSALS.has(String(out?.value))) res.status(HttpStatus.FORBIDDEN);
        return out;
    }

    @Post('assignteam')
    @UseInterceptors(LogInterceptor)
    @ApiId(12)
    async assignTeam(@Body() body: teamSetup, @Req() req: Request): Promise<teamSetupRes> {
        return await this.teamService.teamAssignment(body, req);
    }

    /**
     * Case Users Import (owner 2026-12-10): adds the people of a file to the case, insert only (CaseAdminMiddleware
     * gates it on nCaseid; et_case_members_bulk_add checks again and keeps its own log, so no LogInterceptor).
     * bDryRun true checks the file and writes nothing.
     */
    @Post('members/bulk-add')
    async bulkAddMembers(@Body() body: CaseMembersBulkAddReq, @Req() req?: Request, @Res({ passthrough: true }) res?: Response): Promise<CaseMembersBulkAddRes | Refusal> {
        return answerWithStatus(res, () => this.teamService.bulkAddMembers(body, req));
    }

    /** Case Users Export (owner 2026-12-10): the active members of the case for the Excel file (CaseAdminMiddleware gates it). */
    @Get('members/export')
    async exportMembers(@Query() query: CaseMembersExportReq, @Req() req?: Request, @Res({ passthrough: true }) res?: Response): Promise<CaseMembersExportRes | Refusal> {
        return answerWithStatus(res, () => this.teamService.exportMembers(query, req));
    }
    /** People card (2026-12-11): the People page list with each account's lock (CaseAdminMiddleware + View case). */
    @Get('members/people')
    async casePeople(@Query() query: CaseMembersExportReq, @Res({ passthrough: true }) res?: Response) {
        return answerWithStatus(res, () => this.teamService.casePeople(query));
    }
    /** Add existing user (2026-12-11): a person by the exact email (CaseAdminMiddleware + View case + Add existing user). */
    @Get('members/find')
    async findCaseCandidate(@Query() query: CaseMemberFindReq, @Res({ passthrough: true }) res?: Response) {
        return answerWithStatus(res, () => this.teamService.findCaseCandidate(query));
    }
    @Post('userdelete')
    async deleteUser(@Body() body: UserDeleteReq, @Req() req: Request): Promise<UserDeleteRes> {
        return await this.teamService.deleteUser(body, req);
    }
    
}
