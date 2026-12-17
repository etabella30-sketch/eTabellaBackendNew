import { BadRequestException, Body, Controller, Get, InternalServerErrorException, Logger, Post, Query, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { ContactService } from '../../services/contact/contact.service';
import { CRBuilderReq, CRBuilderRes, CaseContactBuilderReq, CheckMentionExistsReq, CompanyBuilderReq, CompanyBuilderRes, CompanyReq, CompanyRes, ContactBuilderReq, ContactBuilderRes, ContactDeleteReq, ContactFileReq, ContactFileRes, ContactReq, ContactRes, ContactlsReq, ContactlsRes, ContactroleReq, ContactroleRes } from '../../interfaces/contact.interface';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanChangeCaseObject, assertCanReadCaseObjects, CaseAccessGateService } from '@app/global/case-access';
import { isObjectId } from '@app/permissions';

/**
 * Finding P2 (Presentation card, plan 2026-12-13-presentation-card in the front-end repo): et_case_contactbuilder and
 * et_contactbuilder store the body's nCompanyid and nRoleid as they are. $1 organisation, $2 role: the case each is
 * stored in (null when not given or not found).
 */
export const CONTACT_LINK_CASES_SQL = `SELECT (SELECT cc."nCaseid"::text FROM "ContactCompany" cc WHERE cc."nCompanyid" = $1::uuid) AS "company",
 (SELECT cr."nCaseid"::text FROM "ContactRole" cr WHERE cr."nCRoleid" = $2::uuid) AS "role"`;
export const CONTACT_LINK_NOT_IN_CASE = 'That role or organisation is not in this case.';
const CONTACT_LINK_CHECK_FAILED = 'The role or organisation could not be checked. Try again.';
const linkId = (v: unknown): string | null => (isObjectId(v) ? String(v).toLowerCase() : null);

@ApiBearerAuth('JWT')
@ApiTags('contact')
@Controller('contact')
export class ContactController {


    constructor(private readonly contactService: ContactService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService) {
    }

    /**
     * Security finding V7 (permission audit 2026-12-08): the builder procedures edit ('E') and delete ('D') by the
     * object's own id, in whatever case it is. Anything but a create ('N') therefore needs contactdelete's rule first:
     * the token user (nMasterid, stamped by JwtMiddleware) is a platform admin or an active member of the object's own
     * case, access not ended. 400 without an id, 403 on a refusal, 500 when the look-up fails; nothing is written before.
     */
    private async assertCanChangeBuilt(kind: 'contact' | 'company' | 'contactRole', body: { permission?: unknown; nMasterid?: unknown } | undefined, id: unknown, what: string): Promise<string | null | undefined> {
        if (body?.permission === 'N') return undefined;
        return assertCanChangeCaseObject(this.gate, this.db, kind, body?.nMasterid, id,
            { required: `A ${what} id is required`, refused: `You are not permitted to change this ${what}` });
    }

    /**
     * P2: a participant's organisation (nCompanyid) and role (nRoleid) must be stored in its case: the body's case on a
     * create, the stored contact's case on an edit (`storedCase`, from assertCanChangeBuilt). A delete, the 'null'
     * sentinel and a missing link are not looked at. 400 before anything is written; 500 when the look-up fails.
     */
    private async assertLinksInCase(body: { permission?: unknown; nCaseid?: unknown; nCompanyid?: unknown; nRoleid?: unknown } | undefined, storedCase: string | null | undefined): Promise<void> {
        if (body?.permission === 'D') return;
        const company = linkId(body?.nCompanyid);
        const role = linkId(body?.nRoleid);
        if (!company && !role) return;
        const target = linkId(body?.permission === 'N' ? body?.nCaseid : storedCase);
        const refused = new BadRequestException({ msg: -1, value: CONTACT_LINK_NOT_IN_CASE });
        if (!target) throw refused;
        let row: { company?: unknown; role?: unknown } | undefined;
        try {
            const res: any = await this.db.rowQuery(CONTACT_LINK_CASES_SQL, [company, role]);
            if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
            row = res.data[0];
        } catch (error) {
            new Logger('ContactController').error(`contact link check failed: ${(error as Error)?.message ?? error}`);
            throw new InternalServerErrorException({ msg: -1, value: CONTACT_LINK_CHECK_FAILED });
        }
        if (company && linkId(row?.company) !== target) throw refused;
        if (role && linkId(row?.role) !== target) throw refused;
    }

    @Get('getcontactlist')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getContactlist(@Query() query: ContactlsReq): Promise<ContactlsRes[]> {
        return await this.contactService.getContactlist(query);
    }


    @Get('getcontactdetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    @UseInterceptors(LogInterceptor)
    @ApiId(81)
    async getContactDetail(@Query() query: ContactReq): Promise<ContactRes> {
        // Task 20: public.et_contact_detail answers the contact's details by nContactid alone, in any case. The token
        // user (nMasterid, stamped by JwtMiddleware) must be a platform admin or an active member of the contact's case
        // (contactdelete's rule, CASE_OBJECTS_ACCESS_SQL.contact), access not ended. A refusal is thrown before the SP,
        // so the route's LogInterceptor writes no event-log row for it.
        if (!isObjectId(query?.nContactid)) throw new BadRequestException({ msg: -1, value: 'A contact id is required' });
        await assertCanReadCaseObjects(this.gate, this.db, query?.nMasterid, [{ kind: 'contact', ids: [query.nContactid.toLowerCase()] }], 'You are not permitted to read this contact');
        return await this.contactService.getContactDetail(query);
    }

    @Get('contactfiles')
    @UsePipes(new ValidationPipe({ transform: true }))
    async contactFiles(@Query() query: ContactFileReq): Promise<ContactFileRes[]> {
        return await this.contactService.contactFiles(query);
    }

    @Post('contactbuilder')
    async contactBuilder(@Body() body: ContactBuilderReq): Promise<ContactBuilderRes> {
        const storedCase = await this.assertCanChangeBuilt('contact', body, body?.nContactid, 'contact');
        await this.assertLinksInCase(body, storedCase);
        return await this.contactService.contactBuilder(body);
    }

    @Post('contactdelete')
    async contactDelete(@Body() body: ContactDeleteReq): Promise<ContactBuilderRes> {
        // et_contactbuilder deletes (or, permission 'E', overwrites) by nContactid alone: the token user (nMasterid,
        // stamped by JwtMiddleware) must be able to change the contact's case first. Task 19.
        await assertCanChangeCaseObject(this.gate, this.db, 'contact', body?.nMasterid, body?.nContactid,
            { required: 'A contact id is required', refused: 'You are not permitted to delete this contact' });
        return await this.contactService.contactDelete(body);
    }


    @Get('getcompanylist')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCompanylist(@Query() query: CompanyReq): Promise<CompanyRes[]> {
        return await this.contactService.getCompanylist(query);
    }

    @Post('companybuilder')
    async companyBuilder(@Body() body: CompanyBuilderReq): Promise<CompanyBuilderRes> {
        await this.assertCanChangeBuilt('company', body, body?.nCompanyid, 'company');
        return await this.contactService.companyBuilder(body);
    }



    @Get('getcontactrole')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getContactrolelist(@Query() query: ContactroleReq): Promise<ContactroleRes[]> {
        return await this.contactService.getContactrolelist(query);
    }

    @Post('contactrolebuilder')
    async contactroleBuilder(@Body() body: CRBuilderReq): Promise<CRBuilderRes> {
        await this.assertCanChangeBuilt('contactRole', body, body?.nCRoleid, 'contact role');
        return await this.contactService.contactroleBuilder(body);
    }


    // rt new design case role chnages


    @Get('getcontact/caseroles')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getContactCaserolelist(@Query() query: ContactroleReq): Promise<ContactroleRes[]> {
        return await this.contactService.getContactCaserolelist(query);
    }


    @Post('casecontact/rolebuilder')
    async caseContactroleBuilder(@Body() body: CRBuilderReq): Promise<CRBuilderRes> {
        await this.assertCanChangeBuilt('contactRole', body, body?.nCRoleid, 'contact role');
        return await this.contactService.caseContactroleBuilder(body);
    }


    @Post('case/contactbuilder')
    async caseContactBuilder(@Body() body: CaseContactBuilderReq): Promise<ContactBuilderRes> {
        const storedCase = await this.assertCanChangeBuilt('contact', body, body?.nContactid, 'contact');
        await this.assertLinksInCase(body, storedCase);
        return await this.contactService.caseContactBuilder(body);
    }

    @Get('getcontact/companylist')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getContactCompanylist(@Query() query: CompanyReq): Promise<CompanyRes[]> {
        return await this.contactService.getContactCompanylist(query);
    }

    @Get('mentiontag/exists')
    @UsePipes(new ValidationPipe({ transform: true }))
    async checkMentionExists(@Query() query: CheckMentionExistsReq): Promise<CompanyRes[]> {
        return await this.contactService.checkMentionExists(query);
    }

}
