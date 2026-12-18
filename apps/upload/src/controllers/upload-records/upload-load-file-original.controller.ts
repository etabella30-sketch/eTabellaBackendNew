import { Body, Controller, Get, HttpCode, Post, Query, Req, Res, StreamableFile, UploadedFile, UseInterceptors } from '@nestjs/common';
import { FileInterceptor } from '@nestjs/platform-express';
import { ApiBearerAuth, ApiConsumes, ApiTags } from '@nestjs/swagger';
import type { Response } from 'express';
import { AuthCaller, UploadCaller } from '../../auth/upload-access';
import { LoadFileOriginalDownloadQuery, LoadFileOriginalQuery } from '../../interfaces/upload-records.interface';
import {
  LOAD_FILE_ORIGINAL_FIELD, loadFileOriginalMulterOptions, originalContentDisposition,
} from '../../services/upload-records/load-file-original';
import { UploadLoadFileOriginalService } from '../../services/upload-records/upload-load-file-original.service';

/**
 * Original load file (owner decision D1, 2026-12-18; migration 18a; UPLOAD_RECORDS_ENABLED, 404 while off). The page
 * sends the Excel / CSV it read once its rows were taken by the server; a Case Admin of the case or a Super Admin
 * (req.isAdmin, set by JwtMiddleware from the database) can list and download it later from Admin > Processes. The
 * file is streamed through the server: the bucket address is never given out.
 * Not under upload/load-file (its larger JSON body parser is mounted on that path only).
 */
@ApiBearerAuth('JWT')
@ApiTags('upload')
@Controller('upload')
export class UploadLoadFileOriginalController {
    constructor(private readonly original: UploadLoadFileOriginalService) { }

    /** multipart: file (one .xlsx / .csv, at most 25 MB), nCaseid, nUPid, fileName (the name as the person had it). */
    @Post('load-file-original')
    @HttpCode(200)
    @ApiConsumes('multipart/form-data')
    @UseInterceptors(FileInterceptor(LOAD_FILE_ORIGINAL_FIELD, loadFileOriginalMulterOptions()))
    async keep(@UploadedFile() file: Express.Multer.File, @Body() body: any, @AuthCaller() caller: UploadCaller) {
        return this.original.keep(file as any, body ?? {}, caller);
    }

    /** The stored originals of a batch (name, size, SHA-256, when), never their keys. */
    @Get('load-file-original/list')
    async list(@Query() query: LoadFileOriginalQuery, @AuthCaller() caller: UploadCaller, @Req() req: Record<string, unknown>) {
        return this.original.list(query, caller, req?.['isAdmin'] === true);
    }

    /** One original (the newest of the batch unless nOriginalid names one), as an attachment. */
    @Get('load-file-original/download')
    async download(
        @Query() query: LoadFileOriginalDownloadQuery, @AuthCaller() caller: UploadCaller, @Req() req: Record<string, unknown>,
        @Res({ passthrough: true }) res: Response,
    ): Promise<StreamableFile> {
        const file = await this.original.download(query, caller, req?.['isAdmin'] === true);
        res.setHeader('X-Content-Type-Options', 'nosniff');
        res.setHeader('Cache-Control', 'private, no-store');
        return new StreamableFile(file.stream, {
            type: file.contentType,
            disposition: originalContentDisposition(file.cName),
            ...(file.length !== null ? { length: file.length } : {}),
        });
    }
}
