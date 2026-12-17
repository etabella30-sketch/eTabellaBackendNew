import { Body, Controller, Post } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { DocDeleteService } from '../../services/docdelete/docdelete.service';
import { docDeleteApplyReq, docDeleteReq } from '../../interfaces/docdelete.interface';

/**
 * Admin > Case > Documents: delete files, folders and sections (plan FE docs/superpowers/plans/2026-12-16-admin-delete.md).
 * Both routes are signed in and go through DocDeleteKeyMiddleware (DocDeleteModule); the procedure checks again.
 */
@ApiBearerAuth('JWT')
@ApiTags('docdelete')
@Controller('docdelete')
export class DocDeleteController {
    constructor(private readonly docDelete: DocDeleteService) {}

    /** What would be deleted: counts and the first names. Nothing is changed. */
    @Post('preview')
    async preview(@Body() body: docDeleteReq): Promise<Record<string, unknown>> {
        return this.docDelete.preview(body);
    }

    /** Delete, only when what would go still matches the confirmed counts. */
    @Post('apply')
    async apply(@Body() body: docDeleteApplyReq): Promise<Record<string, unknown>> {
        return this.docDelete.apply(body);
    }
}
