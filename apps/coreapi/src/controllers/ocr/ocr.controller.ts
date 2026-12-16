import { Body, Controller, Get, Post, Query } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { IsAdmin } from '@app/global/decorator/isadmin';
import { OcrService } from '../../services/ocr/ocr.service';
import { ocrControlReq, ocrEventsReq, ocrFilesReq, ocrPagesReq, ocrPauseAllReq, ocrRunReq, ocrScopeReq, ocrStartReq } from '../../interfaces/ocr.interface';

/**
 * OCR Phase 2 (plan qa-reports/ocr-cpu-2026-12-16/PHASE2.md): the OCR dialog (scope, start), the run's controls
 * (pause, resume, cancel, retry failed; pause all for a super admin) and the OCR progress page (run, files, pages, live
 * log). Signed in (JwtMiddleware); scope, start and control also pass OcrKeyMiddleware; reads follow Admin > Processes.
 */
@ApiBearerAuth('JWT')
@ApiTags('ocr')
@Controller('ocr')
export class OcrController {
    constructor(private readonly ocr: OcrService) {}

    /** How many files and pages a run would read (POST: picked files can be 2,000 ids). */
    @Post('scope')
    async scope(@Body() body: ocrScopeReq): Promise<Record<string, unknown>> {
        return this.ocr.scope(body);
    }

    /** Start one OCR run. */
    @Post('start')
    async start(@Body() body: ocrStartReq): Promise<Record<string, unknown>> {
        return this.ocr.start(body);
    }

    /** Pause, resume, cancel or retry the failed files of one run. */
    @Post('control')
    async control(@Body() body: ocrControlReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.ocr.control(body, isAdmin === true);
    }

    /** Pause or resume all OCR. Super admin only. */
    @Post('pause-all')
    async pauseAll(@Body() body: ocrPauseAllReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.ocr.pauseAll(body, isAdmin === true);
    }

    @Get('run')
    async run(@Query() query: ocrRunReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.ocr.run(query, isAdmin === true);
    }

    @Get('files')
    async files(@Query() query: ocrFilesReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.ocr.files(query, isAdmin === true);
    }

    @Get('pages')
    async pages(@Query() query: ocrPagesReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.ocr.pages(query, isAdmin === true);
    }

    @Get('events')
    async events(@Query() query: ocrEventsReq, @IsAdmin() isAdmin: boolean): Promise<Record<string, unknown>> {
        return this.ocr.events(query, isAdmin === true);
    }
}
