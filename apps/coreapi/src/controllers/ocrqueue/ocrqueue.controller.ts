import { Controller, Get, Query, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { OcrqueueService } from '../../services/ocrqueue/ocrqueue.service';
import { OCRFilelistQueue } from '../../interfaces/ocrqueue.interface';
import { CaseAccessSessionRoute } from '@app/permissions';

@ApiBearerAuth('JWT')
@ApiTags('ocr')
@Controller('ocrqueue')
export class OcrqueueController {

    constructor(private readonly ocrqueueS: OcrqueueService) {
    }

    @Get('get_ocrlist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getOcrdata(@Query() query: OCRFilelistQueue): Promise<any> {
        return await this.ocrqueueS.getOcrdata(query);
    }

    @Get('get_ocrfilelist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getOcrFiledata(@Query() query: OCRFilelistQueue): Promise<any> {
        return await this.ocrqueueS.getOcrFiledata(query);
    }

}
