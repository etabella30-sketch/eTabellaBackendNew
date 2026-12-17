import { Body, Controller, Delete, Get, Post, Query, Req } from '@nestjs/common';
import { Request } from 'express';
import { assertTeamMemberForCodeTable } from '../../services/code-table-access';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { SetupService } from '../../services/setup/setup.service';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanChangeCaseObject, CaseAccessGateService } from '@app/global/case-access';
import { CaseDetailRes, caseDetailsReq, ContactDetailRes, contactListReq, fileUpdateReq, fileUpdateRes, getValueReq, insertReq, insertRes, ongoinglistReq, OngoingListRes, PresentationReq, PresentationSetUpClearScheduleReq, PresentationSetUpClearScheduleRes, PresentationSetUpDetailReq, PresentationSetUpFilesReq, recentFilesidsReq, recentFilesReq, runningPresentationReq, scheduleDeleteReq, ScheduleDeleteRes, scheduleListReq, ScheduleListRes, setValueReq, setValueRes, StatusUpdateReq, StatusUpdateRes, subTypesReq, TeamReq, TypeRes, TypesReq } from '../../interfaces/setup/setup.interface';

@ApiBearerAuth('JWT')
@ApiTags('Setup')
@Controller('present/setup')
export class SetupController {

    constructor(private setupservice: SetupService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService) {

    }

    @Get('getsetup')
    async getsetup(@Query() query: getValueReq): Promise<any> {
        return await this.setupservice.getsetup(query);
    }

    @Post('setsetup')
    async setsetup(@Body() body: setValueReq): Promise<setValueRes> {
        return await this.setupservice.setsetup(body);
    }


    @Get('getType')
    async getType(@Query() query: TypesReq, @Req() req: Request): Promise<TypeRes[]> {
        // Task 31 fix round 2 (fix1-M6): team only (a code table; the legacy presenter names no case).
        await assertTeamMemberForCodeTable(this.db, req);
        return await this.setupservice.getType(query);
    }


    @Get('getsubType')
    async getsubType(@Query() query: subTypesReq): Promise<TypeRes[]> {
        return await this.setupservice.getsubType(query);
    }


    @Get('teams/users')
    async presentTeamUsers(@Query() query: TeamReq): Promise<TypeRes[]> {
        return await this.setupservice.getTeam(query);
    }

    @Get('list')
    async presentationList(@Query() query: PresentationReq): Promise<TypeRes[]> {
        return await this.setupservice.presentationList(query);
    }

    @Get('caseDetails')
    async caseDetail(@Query() query: caseDetailsReq): Promise<CaseDetailRes> {
        return await this.setupservice.caseDetail(query);
    }

    @Get('contactList')
    async contactList(@Query() query: contactListReq): Promise<ContactDetailRes[]> {
        return await this.setupservice.contactList(query);
    }

    @Get('scheduleList')
    async scheduleList(@Query() query: scheduleListReq): Promise<ScheduleListRes[]> {

        return await this.setupservice.scheduleList(query);
    }

    @Delete('scheduleDelete')
    async scheduleDelete(@Body() body: scheduleDeleteReq): Promise<ScheduleDeleteRes> {
        // et_present_schedule_delete marks present."PMContact" nPCid deleted by that id alone: the token user (nMasterid,
        // stamped by JwtMiddleware) must be able to change the schedule's case first. Task 19.
        await assertCanChangeCaseObject(this.gate, this.db, 'presentSchedule', body?.nMasterid, body?.nPCid,
            { required: 'A schedule id is required', refused: 'You are not permitted to delete this schedule' });
        return await this.setupservice.scheduleDelete(body);
    }

    @Get('ongoinglist')
    async ongoing(@Query() query: ongoinglistReq): Promise<OngoingListRes[]> {
        return await this.setupservice.ongoing(query);
    }

    @Post('insert')
    async insert(@Body() body: insertReq): Promise<insertRes> {
        return await this.setupservice.insert(body);
    }

    @Get('files')
    async getPresentFiles(@Query() query: PresentationSetUpFilesReq): Promise<any> {
        return await this.setupservice.getPresents(query);
    }

    @Get('detail')
    async getPresentSetUpDetail(@Query() query: PresentationSetUpDetailReq): Promise<any> {
        return await this.setupservice.getPresentsSetUpDetail(query);
    }


    @Delete('clearSchedule')
    async clearSchedule(@Body() body: PresentationSetUpClearScheduleReq): Promise<PresentationSetUpClearScheduleRes> {
        return await this.setupservice.clearSchedule(body);
    }

    @Get('homedetail')
    async homeDetail(@Query() query: runningPresentationReq): Promise<any> {
        return await this.setupservice.homeDetail(query);
    }

    @Get('recentFiles')
    async recentFiles(@Query() query: recentFilesReq): Promise<any> {
        return await this.setupservice.recentFiles(query);
    }

    @Post('files_serial_update')
    async files_serial_update(@Body() body: fileUpdateReq): Promise<fileUpdateRes> {
        return await this.setupservice.files_serial_update(body);
    }

    @Post('update_status')
    async update_status(@Body() body: StatusUpdateReq): Promise<StatusUpdateRes> {
        return await this.setupservice.update_status(body);
    }


    @Get('recentFilesIds')
    async recentFilesIds(@Query() query: recentFilesidsReq): Promise<any> {
        return await this.setupservice.recentFilesIds(query);
    }
}