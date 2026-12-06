import { Body, Controller, Get, Post, Query, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { TicketService } from '../../services/ticket/ticket.service';
import { caseListReq, CaseListRes, caseTicketReq, caseTicketRes, clearTicketReq, clearTicketRes, ticketBuilderReq, ticketResolveClearReq, ticketResolveClearRes, ticketResolveReq, ticketResolveRes } from '../../interfaces/ticket.interface';
import { CaseAccessSessionRoute } from '@app/permissions';

@ApiBearerAuth('JWT')
@ApiTags('tickets')
@Controller('ticket')
export class TicketController {

    constructor(private readonly ticketService: TicketService) {
    }


    @Get('tickets')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getCaseTicket(@Query() query: caseTicketReq): Promise<caseTicketRes> {
        return await this.ticketService.getCaseTicket(query);
    }

    @Get('casetickets')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCaseAllTicket(@Query() query: caseTicketReq): Promise<caseTicketRes> {
        return await this.ticketService.getCaseAllTicket(query);
    }

    @Post('clearticket')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async cleartickets(@Body() body: clearTicketReq): Promise<clearTicketRes> {
        return await this.ticketService.clearTickets(body);
    }

    @Post('resolved')
    async ticketResolved(@Body() body: ticketResolveReq): Promise<ticketResolveRes> {
        return await this.ticketService.ticketResolved(body);
    }

    @Post('adminclearticket')
    async admincleartickets(@Body() body: ticketResolveClearReq): Promise<ticketResolveClearRes> {
        return await this.ticketService.clearAdminTickets(body);
    }


    @Get('caselist')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCaselist(@Query() query: caseListReq): Promise<CaseListRes> {
        return await this.ticketService.getCaseList(query);
    }


    @Post('ticketbuilder')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async ticketbuilder(@Body() body: ticketBuilderReq): Promise<clearTicketRes> {
        return await this.ticketService.ticketbuilder(body);
    }
}
