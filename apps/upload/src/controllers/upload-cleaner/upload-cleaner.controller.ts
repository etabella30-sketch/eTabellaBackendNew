import { Controller, ForbiddenException, Get } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { CallerIsAdmin } from '@app/global/case-access';
import { AuthCaller, UploadCaller } from '../../auth/upload-access';
import { UploadCleanerDryRunService } from '../../services/upload-cleaner/upload-cleaner.dry-run.service';

/**
 * Owner decision D2 (2026-12-18): the latest dry-run report of the cleaner of unfinished uploads (what it WOULD remove;
 * nothing is removed). Super admins only: req.isAdmin, which JwtMiddleware sets from UserMaster on every upload route;
 * anyone else, or a request the sign-in check left no admin answer on, gets 403 before the report is read. The route
 * only reads the latest report: it never starts a run and takes no parameter.
 */
@ApiBearerAuth('JWT')
@ApiTags('upload')
@Controller('upload/cleaner')
export class UploadCleanerController {
    constructor(private readonly dryRun: UploadCleanerDryRunService) { }

    @Get('report')
    async report(@AuthCaller() _caller: UploadCaller, @CallerIsAdmin() isAdmin?: boolean) {
        if (isAdmin !== true) throw new ForbiddenException('Only a super admin can see the cleaner report');
        return { mode: this.dryRun.mode(), report: await this.dryRun.latestReport() };
    }
}
