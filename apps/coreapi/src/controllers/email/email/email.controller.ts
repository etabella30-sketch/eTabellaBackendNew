import { BadRequestException, Controller, Get, Query, Res, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { EmailAttachment, EmailparseReq } from 'apps/coreapi/src/interfaces/common';
import { EmailService } from 'apps/coreapi/src/services/email/email/email.service';
import { DbService } from '@app/global/db/pg/db.service';
import { CallerIsAdmin, CaseAccessGateService } from '@app/global/case-access';
import { assertCanReadObject, assertKeyWithinLimit, parseDocumentKey } from 'apps/download/src/auth/download-access';

@ApiBearerAuth('JWT')
@ApiTags('email')
@Controller('email')
export class EmailController {

    constructor(private readonly emailService: EmailService, private readonly db: DbService,
        private readonly gate: CaseAccessGateService) {
    }

    /**
     * Same read rule as the download app's GET /download?cPath: the key must be a case document
     * (doc/case<id>/<file>, else 400), the token user a team member of that case or a platform admin
     * (403 / 500), and, with the access limit on, their access to it not ended (403 / 503). Nothing is
     * fetched from storage before that.
     */
    @Get('getemailparse')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getemailparse(@Query() query: EmailparseReq, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        if (!parseDocumentKey(query.cPath)) throw new BadRequestException({ msg: -1, value: 'Invalid file path' });
        await assertCanReadObject(this.db, query.nMasterid, query.cPath);
        await assertKeyWithinLimit(this.gate, this.db, query.nMasterid, query.cPath, isAdmin);
        return await this.emailService.getemailparse(query);
    }


    /**
     * Task 31 (review C2): the attachment of a .msg by its storage key. Before, anyone signed in read any key; now the
     * rule of getemailparse above runs first (case document key else 400, reader of its case else 403, the limit).
     */
    @Get('getattechment')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getattechment(@Query() query: EmailAttachment, @Res() res: Response, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        if (!parseDocumentKey(query.cPath)) throw new BadRequestException({ msg: -1, value: 'Invalid file path' });
        await assertCanReadObject(this.db, query.nMasterid, query.cPath);
        await assertKeyWithinLimit(this.gate, this.db, query.nMasterid, query.cPath, isAdmin);
        return await this.emailService.downloadAttachment(query, res);
    }


}
