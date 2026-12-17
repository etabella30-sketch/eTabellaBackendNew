import { Body, Controller, Get, HttpCode, Post, Query, Req } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { AuthCaller, UploadCaller } from '../../auth/upload-access';
import { LoadFileResultsQuery, LoadFileRowsReq } from '../../interfaces/upload-records.interface';
import { UploadLoadFileService } from '../../services/upload-records/upload-load-file.service';

/**
 * Load file (upload redesign 2026-12-17, PLAN 7.6; UPLOAD_RECORDS_ENABLED, 404 while off): the page sends the rows it
 * matched; the server writes each document's details when it is saved, also after the page is closed. Only a Case
 * Admin of the case or a Super Admin (req.isAdmin, set by JwtMiddleware from the database) may. Contract:
 * docs/upload-redesign-2026-12-17/LOAD-FILE-SERVER-API.md.
 */
@ApiBearerAuth('JWT')
@ApiTags('upload')
@Controller('upload')
export class UploadLoadFileController {
    constructor(private readonly loadFile: UploadLoadFileService) { }

    /** The matched rows of the batch's load file, in parts of up to 5,000 rows; sending a part again is harmless. */
    @Post('load-file')
    @HttpCode(200)
    async rows(@Body() body: LoadFileRowsReq, @AuthCaller() caller: UploadCaller, @Req() req: Record<string, unknown>) {
        return this.loadFile.register(body as any, caller, req?.['isAdmin'] === true);
    }

    /** The rows of the batch's load file with their results (filled / waiting / no file / failed ...), a page at a time. */
    @Get('load-file/results')
    async results(@Query() query: LoadFileResultsQuery, @AuthCaller() caller: UploadCaller, @Req() req: Record<string, unknown>) {
        return this.loadFile.results(query, caller, req?.['isAdmin'] === true);
    }
}
