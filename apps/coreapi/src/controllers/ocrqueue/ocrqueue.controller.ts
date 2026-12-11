import { Controller, Get, Query, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { OcrqueueService } from '../../services/ocrqueue/ocrqueue.service';
import { OCRFilelistQueue } from '../../interfaces/ocrqueue.interface';
import { CallerIsAdmin } from '@app/global/case-access';

@ApiBearerAuth('JWT')
@ApiTags('ocr')
@Controller('ocrqueue')
export class OcrqueueController {

    constructor(private readonly ocrqueueS: OcrqueueService) {
    }

    @Get('get_ocrlist')
    @UsePipes(new ValidationPipe({ transform: true }))
    // Task 31 fix round 1 (review C1): et_ocr_list ignores nCaseid. A platform admin gets every row; anyone else only
    // the cases where they hold an active team row (filtered here, the SP is unchanged). With nCaseid: member-only (gate).
    async getOcrdata(@Query() query: OCRFilelistQueue, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        return await this.ocrqueueS.getOcrdata(query, isAdmin === true);
    }

    @Get('get_ocrfilelist')
    @UsePipes(new ValidationPipe({ transform: true }))
    // Task 31 fix round 1 (review C1): member-only (lists every OCR file of the case); without nCaseid the SP returns nothing.
    async getOcrFiledata(@Query() query: OCRFilelistQueue): Promise<any> {
        return await this.ocrqueueS.getOcrFiledata(query);
    }

}
