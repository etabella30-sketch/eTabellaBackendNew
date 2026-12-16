import { Controller, Get, Query } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { IsAdmin } from '@app/global/decorator/isadmin';
import { CaseOverviewService } from '../../services/case-overview/case-overview.service';
import { OverviewSummaryReq } from '../../interfaces/case-overview.interface';

/**
 * Admin > Case > Overview (plan .superpowers/sdd/2026-12-16-case-overview). Signed in (JwtMiddleware); who sees which
 * figures (super admin: the whole case; Case Admin: the case and their own teams' work; anyone else: 403) is decided
 * in CaseOverviewService from the token, never from the request.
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
}
