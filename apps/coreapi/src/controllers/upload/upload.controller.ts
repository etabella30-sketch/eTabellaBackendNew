import { BadRequestException, Body, Controller, Get, Post, Query, Req, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { callerOf } from '@app/api-kernel';
import { assertCanChangeCaseObject, assertCanReadCaseObjects, assertCaseAccessLimit, CallerIsAdmin, CaseAccessGateService } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { assertUploadAllowed, dbModulePermissionReader } from '@app/global/utility/module-permission/module-permission';
import { DOCS_SERVICE_KEYS, assertCaseKeys } from '@app/global/utility/module-permission/case-keys';
import { UploadService } from '../../services/upload/upload.service';
import { bundleDetailMDL, caseDetailMDL, checkDuplicacyMDL, clearCompleteMDL, ocrdataMDL, replaceMDL, sectionDetailMDL, uploadDetailMDL, uploadLogMDL, uploadSummaryMDL } from '../../interfaces/upload.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { isObjectId, CaseAccessSessionRoute } from '@app/permissions';
import { assertUploadRouteAccess, bundleIdsOfTree, UPLOAD_CASE_INVALID, UploadRouteRequired, UploadRouteTargets } from './upload-access';

// Every route runs allow() before its service (SEC-U1): the stored procedures behind them check no case membership
// and act on the ids they are given. The caller is the verified token's (etCaller), never a body or query value;
// JwtMiddleware is bound in coreapi's UploadModule.
@ApiBearerAuth('JWT')
@ApiTags('upload')
@Controller('upload')
export class UploadController {

    constructor(private readonly uploadService: UploadService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService,
    ) {

    }
    @Get('casedetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCaseDetail(@Query() query: caseDetailMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nCaseid: query.nCaseid }, ['nCaseid']);
        return await this.uploadService.caseDetail(query);
    }



    @Get('sectiondetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getSectionDetail(@Query() query: sectionDetailMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nSectionid: query.nSectionid }, ['nSectionid']);
        return await this.uploadService.sectionDetail(query);
    }


    @Get('bundle')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCaseList(@Query() query: bundleDetailMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nBundleids: [query.nBundleid] }, ['nBundleid']);
        return await this.uploadService.bundleDetail(query);
    }


    @Post('uploadlog')
    @UseInterceptors(LogInterceptor)
    @ApiId(51)
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async uploadlog(@Body() body: uploadLogMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nCaseid: body.nCaseid, nSectionid: body.nSectionid, nBundleids: [body.nBundleid], nUPid: body.nUPid }, ['nCaseid']);
        return { msg: 1 };
    }

    @Post('checkduplicacy')
    async teamdelete(@Body() body: checkDuplicacyMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        // et_upload_checkduplicacy also reads bundle ids from the tree in d (rows' nBundleid / nParentBundleid).
        const treeBundles = bundleIdsOfTree(body.d);
        if (!treeBundles) throw new BadRequestException(UPLOAD_CASE_INVALID());
        await this.allow(req, isAdmin, {
            nCaseid: body.nCaseid, nSectionid: body.nSectionid, nBundleids: [body.nBundleid, ...treeBundles], nUPid: body.nUPid,
        }, ['nCaseid', 'nSectionid'], true);
        return await this.uploadService.checkForDuplicate(body);
    }


    @Get('uploadsummary')
    @UsePipes(new ValidationPipe({ transform: true }))
    async fetchUploadsummary(@Query() query: uploadSummaryMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nCaseid: query.nCaseid, nSectionid: query.nSectionid, nUPid: query.nUPid }, ['nCaseid']);
        return await this.uploadService.getUploadSummary(query);
    }

    @Get('uploaddetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getUploadDetail(@Query() query: uploadDetailMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nUPid: query.nUPid }, ['nUPid']);
        return await this.uploadService.getUploadetail(query);
    }



    @Get('uploadfilter')
    async checkUploadedChunks(@Query() query: uploadSummaryMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nCaseid: query.nCaseid, nSectionid: query.nSectionid, nUPid: query.nUPid }, ['nCaseid']);
        return await this.uploadService.getUploadFiltered(query);
    }



    @Post('replacefile')
    async replaceFIleDetail(@Body() body: replaceMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        const access = await this.allow(req, isAdmin, { nUDid: body.nUDid }, ['nUDid'], true);
        // Documents card S2 (owner D4 (a)): anyone but a global admin also needs View case and Replace duplicate documents.
        if (!access.bAdmin) await assertCaseKeys(this.db, access.nCaseid, callerOf(req)?.userId, [DOCS_SERVICE_KEYS.REPLACE_DUPLICATES]);
        // et_upload_replacefile overwrites the UploadDetail row (and its document's status) by nUDid alone: the token
        // user (nMasterid, stamped by JwtMiddleware) must be able to use the case of the row's upload job first, the
        // upload app's rule (apps/upload/src/auth/upload-access.ts UPLOAD_CASE_ACCESS_SQL). Task 19 (kept with SEC-U1's
        // allow() above: both rules apply).
        await assertCanChangeCaseObject(this.gate, this.db, 'uploadRow', body?.nMasterid, body?.nUDid,
            { required: 'An upload file id is required', refused: 'You are not permitted to replace this file' });
        return await this.uploadService.replaceFIleDetail(body);
    }


    @Post('clear-completed')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async clearcomplete(@Body() body: clearCompleteMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nCaseid: body.nCaseid, nSectionid: body.nSectionid }, ['nCaseid'], true);
        return await this.uploadService.clearCompleted(body);
    }

    @Get('ocrdata')
    async ocrdata(@Query() body: ocrdataMDL, @Req() req: unknown, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        await this.allow(req, isAdmin, { nUDid: body.nUDid }, ['nUDid']);
        // Task 20: public.et_ocr_data answers the OCR log of the upload row nUDid (documents, file names, status) by the
        // id alone, in any case. The token user (nMasterid, stamped by JwtMiddleware) must be a platform admin or an
        // active member of the case of the row's upload job (replacefile's rule, CASE_OBJECTS_ACCESS_SQL.uploadRow), and
        // their access to it must not have ended. Kept with SEC-U1's allow() above (which has already answered 400 for a
        // missing or malformed nUDid): both rules apply.
        if (!isObjectId(body?.nUDid)) throw new BadRequestException({ msg: -1, value: 'Upload id is required' });
        await assertCanReadCaseObjects(this.gate, this.db, body?.nMasterid, [{ kind: 'uploadRow', ids: [body.nUDid.toLowerCase()] }], 'You are not permitted to read this upload');
        return await this.uploadService.ocrdata(body);
    }

    /**
     * In this order, before the route's service runs:
     *  1. the ids the route needs are there and every id is a uuid: else 400
     *  2. every id named is in one case, and the caller is an active member of it or an active global admin: else
     *     403 'Case access required' (500 when the look-up fails)
     *  3. the per-case access limit (ended caller: the standard 403; check unavailable: 503)
     *  4. upload routes only (checkduplicacy, replacefile, clear-completed): UL then UM, unless the caller is an active
     *     global admin: 403 "You do not have permission to upload to this case." when either is denied and switched
     *     on; 503 "Try again" when the permission cannot be read. Read routes keep membership only (owner decision:
     *     a UL/UM-denied member still sees the upload history).
     */
    private async allow(req: unknown, isAdmin: boolean | undefined, targets: UploadRouteTargets, required: readonly UploadRouteRequired[], upload = false) {
        const nMasterid = callerOf(req)?.userId;
        const access = await assertUploadRouteAccess(this.db, nMasterid, targets, required);
        await assertCaseAccessLimit(this.gate, this.db, nMasterid, [{ nCaseid: access.nCaseid }], undefined, isAdmin);
        if (upload && !access.bAdmin) await assertUploadAllowed(dbModulePermissionReader(this.db), nMasterid as string, access.nCaseid);
        return access;
    }

}
