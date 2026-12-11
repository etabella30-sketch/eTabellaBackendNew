import { Controller, Get, Query, Req, Res, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { callerOf } from '@app/api-kernel';
import { assertCaseAccessLimit, CallerIsAdmin, CaseAccessGateService } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { caseObjectKeyAccess } from '@app/global/utility/filesystem/case-file-access';
import { assertExportAllowed } from '@app/global/utility/module-permission/module-permission';
import { EmailAttachment, EmailparseReq } from 'apps/coreapi/src/interfaces/common';
import { EmailService } from 'apps/coreapi/src/services/email/email/email.service';
import { assertCanReadObject, assertKeyWithinLimit, parseDocumentKey } from 'apps/download/src/auth/download-access';
import { assertEmailDocumentInCase, EXPORT_REQUIRED, keyRefusal } from './email-access';

// Both routes read a .msg from the private bucket (and getemailparse writes attachment copies back): allow() runs
// every check before the service touches the bucket. The caller is the verified token's (etCaller), never a query
// value; JwtMiddleware is bound in CommonModule (mounted by coreapi, download and export).
@ApiBearerAuth('JWT')
@ApiTags('email')
@Controller('email')
export class EmailController {

    constructor(private readonly emailService: EmailService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService,
    ) {
    }

    /**
     * Same read rule as the download app's GET /download?cPath: the key must be a case document
     * (doc/case<id>/<file>, else 400), the token user a team member of that case or a platform admin
     * (403 / 500), and, with the access limit on, their access to it not ended (403 / 503). Nothing is
     * fetched from storage before that. See allow() for the full order.
     */
    @Get('getemailparse')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getemailparse(@Query() query: EmailparseReq, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow('getemailparse', query.cPath, req, isAdmin, query.nId);
        return await this.emailService.getemailparse(query);
    }


    /**
     * Task 31 (review C2): the attachment of a .msg by its storage key. Before, anyone signed in read any key; now the
     * rule of getemailparse above runs first (case document key else 400, reader of its case else 403, the limit).
     */
    @Get('getattechment')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getattechment(@Query() query: EmailAttachment, @Req() req: unknown, @Res() res: Response, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow('getattechment', query.cPath, req, isAdmin);
        return await this.emailService.downloadAttachment(query, res);
    }

    /**
     * In this order, before any bucket read or write:
     *  1. cPath is a case key `doc/case<uuid>/...` or legacy `doc/case<ZnCaseid>/...` (normal, no climb, no leading '/'),
     *     and a case document key of the download app as well (parseDocumentKey, Task 31: one file name directly in
     *     the case folder): else 400 'Invalid file.'. A legacy integer is resolved to its one case uuid (none or
     *     several: 403); every step below then runs on that uuid.
     *  2. the caller is an active member of that case or an active global admin: else 403 'Case access required'
     *  3. getemailparse: nId is that case's document stored at cPath: else 403 'Case access required'
     *  4. the per-case access limit (ended caller: the standard 403; check unavailable: 503); then (Task 31) the
     *     download app's read rule for the key (assertCanReadObject: 403 'You are not permitted to download this
     *     file', 500 on a failed look-up) and its key limit (assertKeyWithinLimit). Both pass whenever 2 and 4 did;
     *     they are kept so neither branch's rule is lost.
     *  5. Export / Download where EXPORT_REQUIRED says so: else 403 with the owner sentence
     * A failed look-up answers 500 'Could not check access to this file.'
     */
    private async allow(route: keyof typeof EXPORT_REQUIRED, cPath: string, req: unknown, isAdmin: boolean | undefined, nBundledetailid?: string): Promise<void> {
        if (!parseDocumentKey(cPath)) throw keyRefusal(400);
        const nMasterid = callerOf(req)?.userId;
        const access = await caseObjectKeyAccess(this.db, nMasterid, cPath);
        if (access.ok === false) throw keyRefusal(access.status);
        if (route === 'getemailparse') await assertEmailDocumentInCase(this.db, nBundledetailid, access.nCaseid, cPath);
        await assertCaseAccessLimit(this.gate, this.db, nMasterid, [{ nCaseid: access.nCaseid }], undefined, isAdmin);
        // Task 31 (access-limit release): the download app's read rule and key limit as well, on the same token user.
        await assertCanReadObject(this.db, nMasterid as string, cPath);
        await assertKeyWithinLimit(this.gate, this.db, nMasterid, cPath, isAdmin);
        if (EXPORT_REQUIRED[route]) await assertExportAllowed(this.db, nMasterid, access.scope);
    }

}
