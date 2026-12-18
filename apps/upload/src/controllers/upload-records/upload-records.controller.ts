import { Body, Controller, HttpCode, Post } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { AuthCaller, UploadCaller } from '../../auth/upload-access';
import { CancelRemainingReq } from '../../interfaces/upload-records.interface';
import { UploadCancelService } from '../../services/upload-records/upload-cancel.service';

/**
 * Upload records 2026-12-17 (UPLOAD_RECORDS_ENABLED): routes of the upload page and Processes. Every route answers 404
 * while the switch is off. The caller is the signed-in user (UploadCallerMiddleware), checked like the other upload routes.
 */
@ApiBearerAuth('JWT')
@ApiTags('upload')
@Controller('upload')
export class UploadRecordsController {
    constructor(private readonly cancel: UploadCancelService) { }

    /** Cancel remaining upload (PLAN 5, D5): the batch's files not yet saved are marked cancelled; saved documents stay. */
    @Post('cancel-remaining')
    @HttpCode(200)
    async cancelRemaining(@Body() body: CancelRemainingReq, @AuthCaller() caller: UploadCaller) {
        return this.cancel.cancelRemaining(body, caller);
    }
}
