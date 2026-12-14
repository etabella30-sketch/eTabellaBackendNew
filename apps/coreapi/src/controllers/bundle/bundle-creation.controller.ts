import { Body, Controller, Get, Post, Query, Req, UseInterceptors } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { BundleCreationService } from '../../services/bundle/bundle-creation.service';
import { BundleBuildReq, BundleBuildRes, DeleteBundlesReq, DeleteBundlesRes, FileRenameReq, FileRenameRes, PasteBundlesReq, PasteBundlesRes, PermissionReq, PermissionRes, SectionBuildReq, SectionBuildRes, UndoBundlesReq, updateBundleDetailReq, updateBundleDetailRes, updateBundleReq, updateBundleRes, updateTabReq, updateTabsReq, paginationOverviewReq, paginationFilesReq, updateDetailsReq, moveCopyFilesReq, folderOrderReq, folderOrderSaveReq, autotabPreviewReq, autotabApplyReq, autotabUndoReq, autotabStartReq, UserSectionBuildReq } from '../../interfaces/bundle.management';
import { deleteRecentReq, deleteRecentRes, insertRecentReq, insertRecentRes, shareSectionbundleReq } from '../../interfaces/bundle.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { RedisCacheService } from '../../services/redis-cache/redis-cache/redis-cache.service';
import { CaseAccessSessionRoute } from '@app/permissions';
import { CallerIsAdmin } from '@app/global/case-access';

@ApiBearerAuth('JWT')
@ApiTags('bundles-creations')
@Controller('bundles-creations')
export class BundleCreationController {

    constructor(private readonly bundleService: BundleCreationService,
        private readonly RCService: RedisCacheService
    ) {
    }


    @Post('sectionbuilder')
    async sectionBuilder(@Body() body: SectionBuildReq): Promise<SectionBuildRes> {
        return await this.bundleService.sectionBuilder(body);
    }


    @Post('bundlebuilder')
    async bundleBuilder(@Body() body: BundleBuildReq): Promise<BundleBuildRes> {
        const res = await this.bundleService.bundleBuilder(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }

    @Post('renamefile')
    async renameFile(@Body() body: FileRenameReq): Promise<FileRenameRes> {
        const res = await this.bundleService.fileRename(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    @Post('setpermission')
    @UseInterceptors(LogInterceptor)
    @ApiId(18)
    async setPermission(@Body() body: PermissionReq): Promise<PermissionRes> {
        const res = await this.bundleService.setPermission(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    @Post('deletebundles')
    async deleteBundles(@Body() body: DeleteBundlesReq): Promise<DeleteBundlesRes> {
        const res = await this.bundleService.deleteBundles(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    @Post('copybundles')
    @UseInterceptors(LogInterceptor)
    @ApiId(31)
    async copyBundles(@Body() body: PasteBundlesReq): Promise<PasteBundlesRes> {
        const res = await this.bundleService.copyBundles(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    @Post('cutbundles')
    @UseInterceptors(LogInterceptor)
    @ApiId(32)
    async cutBundles(@Body() body: PasteBundlesReq): Promise<PasteBundlesRes> {
        const res = await this.bundleService.cutBundles(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    @Post('undobundles')
    @UseInterceptors(LogInterceptor)
    @ApiId(32)
    async undoBundles(@Body() body: UndoBundlesReq): Promise<PasteBundlesRes> {
        const res = await this.bundleService.undoBundles(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    @Post('updatebundledetail')
    async updateBundleDetail(@Body() body: updateBundleDetailReq): Promise<updateBundleDetailRes> {
        const data = await this.bundleService.updateBundleDetail(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return data;
    }


    @Post('updatetag')
    async updateBundleTag(@Body() body: updateBundleReq): Promise<updateBundleRes> {
        const res = this.bundleService.updateBundleTag(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    /** Admin > Case > Documents: many tab references at once (super admin or case admin; checked in the service). */
    /** Admin > Case > Documents: page-numbering figures of one section (read only; super admin or case admin). */
    @Get('paginationoverview')
    async paginationOverview(@Query() query: paginationOverviewReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        return this.bundleService.paginationOverview(query, !!req?.['isAdmin']);
    }

    /** Admin > Case > Documents: the files behind "not paginated" / "without a tab reference" (read only; super admin or case admin). */
    @Get('paginationfiles')
    async paginationFiles(@Query() query: paginationFilesReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        return this.bundleService.paginationFiles(query, !!req?.['isAdmin']);
    }

    @Post('updatetabs')
    async updateFileTabs(@Body() body: updateTabsReq, @Req() req: Record<string, unknown>): Promise<updateBundleRes> {
        const res = await this.bundleService.updateFileTabs(body, !!req?.['isAdmin']);
        if (res?.msg === 1) this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    /** Admin > Case > Documents "Edit columns": Bundle, Tab, Name, Exhibit no., Date of many rows (super admin or case admin). */
    @Post('updatedetails')
    async updateFileDetails(@Body() body: updateDetailsReq, @Req() req: Record<string, unknown>): Promise<updateBundleRes> {
        const res = await this.bundleService.updateFileDetails(body, !!req?.['isAdmin']);
        if (res?.msg === 1) this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    /*
     * Admin > Case > Documents "Arrange sub-folders" and "Number tabs below this folder" (plan
     * qa-reports/tab-reference-assign-2026-12-14). Super admin or case admin, checked in the service and the procedures;
     * the POST routes also need "Edit tab and folder references" (DocsReferencesMiddleware, bundle-creation.module.ts).
     */

    /** The sub-folders of one folder (or of the top of a section) in their order (read only). */
    @Get('folderorder')
    async folderOrder(@Query() query: folderOrderReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        return this.bundleService.folderOrder(query, !!req?.['isAdmin']);
    }

    /** Save the order of the sub-folders of one folder. */
    @Post('folderorder')
    async saveFolderOrder(@Body() body: folderOrderSaveReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        return this.bundleService.saveFolderOrder(body, !!req?.['isAdmin']);
    }

    /** Back to A-Z for the sub-folders of one folder. */
    @Post('folderorder/reset')
    async resetFolderOrder(@Body() body: folderOrderReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        return this.bundleService.resetFolderOrder(body, !!req?.['isAdmin']);
    }

    /** The numbering of every file and folder below one folder; nothing is saved. */
    @Post('autotab/preview')
    async autotabPreview(@Body() body: autotabPreviewReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        return this.bundleService.autotabPreview(body, !!req?.['isAdmin']);
    }

    /** Save a previewed numbering (only if it is still exactly the one previewed). */
    @Post('autotab/apply')
    async autotabApply(@Body() body: autotabApplyReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        const res = await this.bundleService.autotabApply(body, !!req?.['isAdmin']);
        if (res?.['msg'] === 1) this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }

    /** The start "Number tabs below…" fills in for one folder (its last start, kept by the server); nothing is saved. */
    @Post('autotab/start')
    async autotabStart(@Body() body: autotabStartReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        return this.bundleService.autotabStart(body, !!req?.['isAdmin']);
    }

    /** Undo one saved numbering run (only if nothing it changed was changed since). */
    @Post('autotab/undo')
    async autotabUndo(@Body() body: autotabUndoReq, @Req() req: Record<string, unknown>): Promise<Record<string, unknown>> {
        const res = await this.bundleService.autotabUndo(body, !!req?.['isAdmin']);
        if (res?.['msg'] === 1) this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    /** Admin > Case > Documents "Move to" (super admin or case admin; checked in the service and the procedure). */
    @Post('movefiles')
    @UseInterceptors(LogInterceptor)
    @ApiId(32)
    async moveFiles(@Body() body: moveCopyFilesReq, @Req() req: Record<string, unknown>): Promise<updateBundleRes> {
        const res = await this.bundleService.moveFiles(body, !!req?.['isAdmin']);
        if (res?.msg === 1) this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    /** Admin > Case > Documents "Copy to" (super admin or case admin; checked in the service and the procedure). */
    @Post('copyfiles')
    @UseInterceptors(LogInterceptor)
    @ApiId(31)
    async copyFiles(@Body() body: moveCopyFilesReq, @Req() req: Record<string, unknown>): Promise<updateBundleRes> {
        const res = await this.bundleService.copyFiles(body, !!req?.['isAdmin']);
        if (res?.msg === 1) this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    @Post('updatetab')
    async updateFileTab(@Body() body: updateTabReq): Promise<updateBundleRes> {
        const res = this.bundleService.updateFileTab(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }



    @Post('clearrecent')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async clearRecent(@Body() body: deleteRecentReq): Promise<deleteRecentRes> {
        return await this.bundleService.clearRecent(body);
    }

    @Post('usersectionbuilder')
    async usersectionBuilder(@Body() body: UserSectionBuildReq): Promise<SectionBuildRes> {
        return await this.bundleService.userSectionBuilder(body);
    }

    @Post('sharesectionbundle')
    async share_sectionbundle(@Body() body: shareSectionbundleReq): Promise<any> {
        const res = await this.bundleService.share_sectionbundle(body);
        this.RCService.updateCache(body, ['bundledetail']);
        return res;
    }


    @Post('insert/recent')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async insertRecent(@Body() body: insertRecentReq, @CallerIsAdmin() isAdmin?: boolean): Promise<insertRecentRes> {
        return await this.bundleService.insertRecent(body, isAdmin === true);
    }

}
