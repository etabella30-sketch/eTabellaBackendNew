import { Body, Controller, Delete, Get, Post, Query, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiTags } from '@nestjs/swagger';
import { MarknavService } from '../../services/marknav/marknav.service';
import { AllListReq, CompanyParams, DocListReq, FactCompParams, FactLinkListReq, FactListReq, HistoryDeleteReq, HistoryExistReq, HistoryInsertReq, MarknavUserlistReq, MarknavUserlistRes, quickMarkParams } from '../../interfaces/marknav.interface';
import { CaseAccessSessionRoute } from '@app/permissions';

@ApiTags('Marknav')
@Controller('marknav')
export class MarknavController {


    constructor(
        private markNavService: MarknavService
    ) { }

    // GET marknav/all and marknav/quickmarklist are the shared Mark Navigator feature since Phase 8 of the shared-libraries
    // plan (@app/rt-features/marknav MarkNavigatorController over MarkNavigatorService, mounted in realtime-server.module.ts).

    @Get('factlist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
    async getFactlist(@Query() query: FactListReq): Promise<any> {
        return this.markNavService.getFactlist(query);
    }

    @Get('factcompanylist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
    async getCompanylist(@Query() query: CompanyParams): Promise<any> {
        return this.markNavService.getCompanylist(query);
    }

    @Get('factbycompany')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
    async getFactByCompany(@Query() query: FactCompParams): Promise<any> {
        return this.markNavService.getFactByCompany(query);
    }

    @Get('factlinklist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
    async getFactlinks(@Query() query: FactLinkListReq): Promise<any> {
        return this.markNavService.getFactlinks(query);
    }

    @Get('doclinks')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
    async getDocLinks(@Query() query: DocListReq): Promise<any> {
        return this.markNavService.getDoclinks(query);
    }


    @Post('history/insert')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async insertHistory(@Body() body: HistoryInsertReq): Promise<any> {
        return this.markNavService.insertHistory(body);
    }

    @Delete('history/delete')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async deleteHistory(@Query() query: HistoryDeleteReq): Promise<any> {
        return this.markNavService.deleteHistory(query);
    }

    @Get('history/exist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getHistoryExist(@Query() query: HistoryExistReq): Promise<any> {
        return this.markNavService.getHistoryExist(query);
    }

    // @GEt('history/insert')
    // async deleteHighlights(@Body() body: deleteHighlightsRequestBody): Promise<any> {
    //     return this.factservice.deleteHighlights(body, 'D');
    // }


    @Get('marknavteamusers')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
    async getMarknavTeamUsers(@Query() query: MarknavUserlistReq): Promise<MarknavUserlistRes[]> {
        console.log("alok query", query);
        return await this.markNavService.getMarknavTeamUsers(query);
    }

}
