import { Body, Controller, Get, Post, Query } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { IsAdmin } from '@app/global/decorator/isadmin';
import { CaseOverviewService } from '../../services/case-overview/case-overview.service';
import {
    KeyDateRemoveReq, KeyDateSaveReq, KeyDatesReq, OverviewChangesReq, OverviewSummaryReq,
} from '../../interfaces/case-overview.interface';

/**
 * Admin > Case > Overview (plan .superpowers/sdd/2026-12-16-case-overview). Signed in (JwtMiddleware); who sees which
 * figures (super admin: the whole case; Case Admin: the case and their own teams' work; anyone else: 403), and who
 * reads or edits key dates, is decided in CaseOverviewService from the token, never from the request.
 */
@ApiBearerAuth('JWT')
@ApiTags('case-overview')
@Controller('case-overview')
export class CaseOverviewController {
    constructor(private readonly overview: CaseOverviewService) {}

    /** Every count of the Overview page for one case: documents, pagination, realtime, people, work per team. */
    @Get('summary')
    async summary(@Query() q: OverviewSummaryReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.overview.summary(q, isAdmin === true);
    }

    /** Key dates (Task 5): the live key dates of the case, by date. Super admin or a Case Admin of the case (D3). */
    @Get('keydates')
    async keyDates(@Query() q: KeyDatesReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.overview.keyDates(q, isAdmin === true);
    }

    /** Adds a key date, or changes one of this case. Super admin, or a Case Admin with Edit case details and View case (D2). */
    @Post('keydate')
    async saveKeyDate(@Body() body: KeyDateSaveReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.overview.saveKeyDate(body, isAdmin === true);
    }

    /** Marks a key date of this case removed; the row is kept (nothing is ever deleted). Same rights as saving. */
    @Post('keydate/remove')
    async removeKeyDate(@Body() body: KeyDateRemoveReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.overview.removeKeyDate(body, isAdmin === true);
    }

    /** Recent changes (Task 6): newest first, nLimit 1-50 (default 8). Super admin: all; a Case Admin: case-level + own teams. */
    @Get('changes')
    async changes(@Query() q: OverviewChangesReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.overview.changes(q, isAdmin === true);
    }
}
