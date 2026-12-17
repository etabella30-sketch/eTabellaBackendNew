import { Body, Controller, Get, Post, Query } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { IsAdmin } from '@app/global/decorator/isadmin';
import { ProcessesService } from '../../services/processes/processes.service';
import { processCancelReq, processListReq, processOneReq, processSummaryReq } from '../../interfaces/processes.interface';

/**
 * Admin > Processes (plan qa-reports/auto-hyperlink-2026-12-15, phase A): background runs (upload, OCR, pagination,
 * auto hyperlink, ...) with their progress, kept after the window is closed. Signed in (JwtMiddleware); who sees which
 * runs is decided in ProcessesService from the token.
 */
@ApiBearerAuth('JWT')
@ApiTags('processes')
@Controller('processes')
export class ProcessesController {
    constructor(private readonly processes: ProcessesService) {}

    /** Runs, open ones first, newest first; filters kind and status; paged. */
    @Get('list')
    async list(@Query() query: processListReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.processes.list(query, isAdmin === true);
    }

    /** One run and its failed or skipped files. */
    @Get('one')
    async one(@Query() query: processOneReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.processes.one(query, isAdmin === true);
    }

    /** Per kind: running, waiting, stalled, failed in the last 24 hours (dashboard card). */
    @Get('summary')
    async summary(@Query() query: processSummaryReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.processes.summary(query, isAdmin === true);
    }

    /** Ask a waiting or running run to stop after the file it is on. */
    @Post('cancel')
    async cancel(@Body() body: processCancelReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.processes.cancel(body, isAdmin === true);
    }
}
