import { DbService } from '@app/global/db/pg/db.service';
import { BadRequestException, ForbiddenException, Injectable, InternalServerErrorException, Optional } from '@nestjs/common';
import { BundleDetailReq, BundleDetailRes, BundleLinksReq, BundleLinksRes, BundleReq, BundleRes, BundleSearchReq, BundleSearchRes, BundleIndexReq, BundleUploadReq, BundlesPermissionReq, BundlesPermissionRes, BundletabReq, BundletabRes, BundletagReq, BundletagRes, FileLinkReq, SectionReq, SectionRes, TeamUsersReq, TeamUsersRes, bundleTypesReq, bundleTypesRes, checkIssuetagReq, deleteRecentReq, deleteRecentRes, displayReq, filedataReq, filedataRes, pagginationReq, pagginationRes, recentFileReq, recentFileRes, shareSectionbundleReq, getbundleSharedReq, shareUserbundleReq, displayFilesReq, getFileids, getFiletypes, insertRecentReq, insertRecentRes, } from '../../interfaces/bundle.interface';
import { BundleBuildReq, BundleBuildRes, DeleteBundlesReq, DeleteBundlesRes, downloadChangeSerialReq, downloadSFileReq, downloadSFileRes, FileRenameReq, FileRenameRes, PasteBundlesReq, PasteBundlesRes, PermissionReq, PermissionRes, SectionBuildReq, SectionBuildRes, UndoBundlesReq, UndoBundlesRes, updateBundleDetailReq, updateBundleDetailRes, updateBundleReq, updateBundleRes, updateTabReq, updateTabsReq, paginationOverviewReq, paginationFilesReq, PAGINATION_FILES_MAX, moveCopyFilesReq, MOVE_COPY_MAX, updateDetailsReq, updateDetailsFile, UPDATE_DETAILS_MAX, folderOrderReq, folderOrderSaveReq, autotabPreviewReq, autotabApplyReq, autotabUndoReq, autotabStartReq, UserSectionBuildReq, } from '../../interfaces/bundle.management';
import { Queue } from 'bull';
import { InjectQueue } from '@nestjs/bull';
import { LogService } from '@app/global/utility/log/log.service';
import { UtilityService } from '../utility/utility.service';
import { linkexplorerReq } from '../../interfaces/individual.interface';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { SavedSearchDeleteReq, SavedSearchListReq, SavedSearchSaveReq, SavedSearchRes } from '../../interfaces/savedsearch.interface';
import { assertCanCreateUserSection } from './section-create-gate';
import { assertCanInsertRecent, filterRecentFiles } from './recent-files-gate';
import { addedShareRecipients } from '@app/permissions/share-notifications';
import { unsafeDocumentSearchQuery } from '@app/api-kernel';
import { SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { assertCanChangeCaseObjectsAsTeam, CaseAccessGateService } from '@app/global/case-access';

/** The refusal of DELETE bundles/saved-search for a caller the case-team rule refuses (Task 26). */
const SAVED_SEARCH_DELETE_REFUSED = 'You are not permitted to delete this saved search';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';

@Injectable()
export class BundleCreationService {

    /**
     * Sidebar render order by `cFoldertype` code. Backend controls the layout
     * via this single source of truth — frontend trusts whatever order comes
     * back. Codes match the real values in `SectionMaster.cFoldertype`.
     * Unknown types sort to the end.
     */
    // The eight document reads of the RT page (sections, usersections, bundle, bundledetail, bundledetail-search,
    // folder-search, index, filedata) and the section type order run in @app/rt-features/documents since Phase 10c of
    // the shared-libraries plan (DocumentsService, which BundlesController binds).

    constructor(private db: DbService,
        @InjectQueue('delete-files') private deleteFileQueue: Queue,
        @InjectQueue('copy-files') private copyFileQueue: Queue, private readonly logService: LogService,
        private utility: UtilityService,
        // gate: Nest injects it (CaseAccessGateService, the global CaseAccessModule of CoreapiModule). @Optional() lets a
        // spec that builds the service by hand leave it out: the access limit then cannot pass while CASE_ACCESS_ENFORCE
        // is on (fails closed, 503), as coreapi FactService.
        @Optional() private readonly gate?: CaseAccessGateService,
    ) {

    }


    /** List the current user's saved searches for a case (newest first). */
    async listSavedSearches(body: SavedSearchListReq): Promise<SavedSearchRes[]> {
        const res = await this.db.executeRef('savedsearch_list', body);
        if (!res.success || !Array.isArray(res.data?.[0])) throw new InternalServerErrorException('Unable to load saved searches');
        return res.data[0];
    }

    /** Create or update (upsert) a saved search; returns the saved row. */
    async saveSearch(body: SavedSearchSaveReq): Promise<SavedSearchRes> {
        const res = await this.db.executeRef('savedsearch_save', body);
        if (res.success) return res.data[0]?.[0] ?? { msg: 1 };
        return { msg: -1, value: 'Failed to save', error: res.error };
    }

    /** Soft-delete a saved search the user owns. */
    async deleteSavedSearch(body: SavedSearchDeleteReq): Promise<SavedSearchRes> {
        // Task 26 (C1 writes, audit §3.2): et_savedsearch_delete soft-deletes for the search's owner in any case. Before
        // it, the token user (nMasterid, stamped by JwtMiddleware) must be a platform admin, an ACTIVE member of the
        // search's case, or its owner assigned to a session of that case; then the access limit of that case (403 / 503;
        // a failed look-up 500). The SP's owner rule still runs after.
        await assertCanChangeCaseObjectsAsTeam(this.gate, this.db, 'savedSearch', body?.nMasterid, [body?.nSearchid], SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL, SAVED_SEARCH_DELETE_REFUSED);
        const res = await this.db.executeRef('savedsearch_delete', body);
        if (res.success) return res.data[0]?.[0] ?? { msg: 1 };
        return { msg: -1, value: 'Failed to delete', error: res.error };
    }


    async getBundleLinks(body: BundleLinksReq): Promise<BundleLinksRes> {
        let res = await this.db.executeRef('bundle_links', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getSearchedBundles(body: bundleTypesReq): Promise<any> {
        // et_admin_searched_bundles glues contentType and parts of the filter into its SQL (security finding V3).
        if (unsafeDocumentSearchQuery(body as unknown as Record<string, unknown>)) throw new BadRequestException({ msg: -1, value: 'This request is not valid.' });
        let res = await this.db.executeRef('admin_searched_bundles', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async getTeamsUsers(body: TeamUsersReq): Promise<TeamUsersRes> {
        let res = await this.db.executeRef('teams_users', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getBunlesPermissions(body: BundlesPermissionReq): Promise<BundlesPermissionRes> {
        let res = await this.db.executeRef('bundles_permissions', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async getBundleTypes(body: bundleTypesReq): Promise<bundleTypesRes> {
        // et_admin_bundles_filetypes glues contentType and parts of the filter into its SQL (security finding V3).
        if (unsafeDocumentSearchQuery(body as unknown as Record<string, unknown>)) throw new BadRequestException({ msg: -1, value: 'This request is not valid.' });
        let res = await this.db.executeRef('admin_bundles_filetypes', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async getPaggination(body: pagginationReq): Promise<pagginationRes> {
        let res = await this.db.executeRef('admin_bundles_pagination_data', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async sectionBuilder(body: SectionBuildReq): Promise<SectionBuildRes> {
        let res = await this.db.executeRef('sectionbuilder', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }


    async bundleBuilder(body: BundleBuildReq): Promise<BundleBuildRes> {
        let res = await this.db.executeRef('bundlebuilder', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }


    async fileRename(body: FileRenameReq): Promise<FileRenameRes> {
        let res = await this.db.executeRef('rename_bundledetail', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to update', error: res.error }
        }
    }

    async setPermission(body: PermissionReq): Promise<PermissionRes> {
        let res = await this.db.executeRef('update_bundles_permisssoins', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to update', error: res.error }
        }
    }


    /**
     * The four legacy routes deletebundles, copybundles, cutbundles and undobundles are switched off (security
     * findings V1 / V2, owner's decision 2026-12-08). Their procedures (et_delete_bundles, et_copy_bundles,
     * et_cut_bundles, et_undo_bundles) act on file and folder ids alone, with no case, owner or role check, so any
     * signed-in account could delete, copy or move the documents of any case. No 3.0 screen calls them: Admin > Case >
     * Documents uses moveFiles / copyFiles below, which check the caller and every id. Nobody is let through here,
     * super admin included; a route that is needed again must come back with its own checks.
     */
    private refuseLegacyBundleRoute(): never {
        throw new ForbiddenException({ msg: -1, value: 'This action is no longer available.' });
    }

    async deleteBundles(_body: DeleteBundlesReq): Promise<DeleteBundlesRes> {
        return this.refuseLegacyBundleRoute();
    }

    async copyBundles(_body: PasteBundlesReq): Promise<PasteBundlesRes> {
        return this.refuseLegacyBundleRoute();
    }

    async cutBundles(_body: PasteBundlesReq): Promise<PasteBundlesRes> {
        return this.refuseLegacyBundleRoute();
    }

    async undoBundles(_body: UndoBundlesReq): Promise<UndoBundlesRes> {
        return this.refuseLegacyBundleRoute();
    }

    async updateBundleDetail(body: updateBundleDetailReq): Promise<updateBundleDetailRes> {
        let res = await this.db.executeRef('admin_update_bundledetail', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to update', error: res.error }
        }
    }


    async updateBundleTag(body: updateBundleReq): Promise<updateBundleRes> {
        // owner 2026-12-14: a blank reference takes the folder's reference away. The query builder turns a null text
        // value (c…) into '', so the field is left out: the procedure reads null and the folder has no reference (never
        // ''). Auto numbers every folder and file below from the reference, so it needs one.
        const blank = typeof body.cBundletag === 'string' && body.cBundletag.trim() === '';
        if (blank && body.bisAutoassign) return { msg: -1, value: 'Give the reference to number from.' };
        const { cBundletag: _blank, ...withoutReference } = body;
        let res = await this.db.executeRef('admin_update_bundle_tag', blank ? withoutReference : body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to update', error: res.error }
        }
    }


    async updateFileTab(body: updateTabReq): Promise<updateBundleRes> {
        let res = await this.db.executeRef('admin_update_bundle_tab', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to update', error: res.error }
        }
    }


    /**
     * Admin > Case > Documents: save the tab references of many documents at once (inline "Edit tabs" and the Excel
     * upload). Only a super admin or an admin of this case may; the procedure checks it again, refuses the whole list
     * if any document is not in this case folder, and logs the old values (Batchlog / BatchlogDetail).
     */
    /**
     * Admin > Case > Documents: page-numbering figures of one section (PDFs, numbered, not numbered, without a tab).
     * Read only. Only a super admin or an admin of this case may; et_admin_pagination_overview checks it again and
     * that the section belongs to the case.
     */
    async paginationOverview(query: paginationOverviewReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        if (!isSuperAdmin && !(query.nMasterid && await isCaseAdmin(this.db, query.nCaseid, query.nMasterid))) {
            throw new ForbiddenException({ msg: -1, value: 'Case Admin rights required' });
        }
        const res = await this.db.executeRef('admin_pagination_overview', {
            nCaseid: query.nCaseid,
            nSectionid: query.nSectionid,
            nMasterid: query.nMasterid,
        });
        const row = res.success ? res.data?.[0]?.[0] : null;
        return row ?? { msg: -1, value: 'Failed to read the page numbering figures' };
    }

    /**
     * Admin > Case > Documents: the files behind "not paginated" / "without a tab reference" of the pagination strip,
     * each with the folders it is in (top folder first). Read only; same rights as paginationOverview, checked again
     * by et_admin_pagination_files. At most PAGINATION_FILES_MAX files; `total` is how many there are in all.
     */
    async paginationFiles(query: paginationFilesReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        if (!isSuperAdmin && !(query.nMasterid && await isCaseAdmin(this.db, query.nCaseid, query.nMasterid))) {
            throw new ForbiddenException({ msg: -1, value: 'Case Admin rights required' });
        }
        const res = await this.db.executeRef('admin_pagination_files', {
            nCaseid: query.nCaseid,
            nSectionid: query.nSectionid,
            nMasterid: query.nMasterid,
            cState: query.cState,
            nLimit: PAGINATION_FILES_MAX,
        });
        if (!res.success) return { msg: -1, value: 'Failed to read the files' };
        const rows: Record<string, unknown>[] = res.data?.[0] ?? [];
        if (rows[0] && rows[0]['msg'] !== 1) return rows[0];
        return {
            msg: 1,
            total: Number(rows[0]?.['nTotal'] ?? 0),
            files: rows.map(r => ({
                nBundledetailid: r['nBundledetailid'], nBundleid: r['nBundleid'] ?? null, cFilename: r['cFilename'],
                cTab: r['cTab'] ?? null, cPage: r['cPage'] ?? null, jPath: r['jPath'] ?? [],
            })),
        };
    }

    async updateFileTabs(body: updateTabsReq, isSuperAdmin: boolean): Promise<updateBundleRes> {
        if (!isSuperAdmin && !(body.nMasterid && await isCaseAdmin(this.db, body.nCaseid, body.nMasterid))) {
            throw new ForbiddenException({ msg: -1, value: 'Case Admin rights required' });
        }
        const ids = body.jTabs.map(t => t.nBundledetailid.toLowerCase());
        if (new Set(ids).size !== ids.length) {
            throw new BadRequestException({ msg: -1, value: 'The same document is listed more than once.' });
        }
        const res = await this.db.executeRef('admin_update_bundle_tabs', {
            nCaseid: body.nCaseid,
            nSectionid: body.nSectionid,
            nMasterid: body.nMasterid,
            cSource: body.cSource ?? null,
            jTabs: body.jTabs.map(t => ({ nBundledetailid: t.nBundledetailid, cTab: t.cTab })),
        });
        const row = res.success ? res.data?.[0]?.[0] : null;
        return row ?? { msg: -1, value: 'Failed to update the tab references' };
    }


    /**
     * Admin > Case > Documents "Edit columns" and the batch file in Excel: Bundle (folder reference), Tab, Name, Exhibit
     * no., Date, Description and Author (the last two since migration 2026-12-14 batch_file_details) of many rows of
     * one section, all or nothing. Only a super admin or an admin of this case may; et_admin_update_bundle_details checks
     * it again, keeps everything in the section, refuses clashing names and logs every change in the batch log.
     */
    async updateFileDetails(body: updateDetailsReq, isSuperAdmin: boolean): Promise<updateBundleRes> {
        if (!isSuperAdmin && !(body.nMasterid && await isCaseAdmin(this.db, body.nCaseid, body.nMasterid))) {
            throw new ForbiddenException({ msg: -1, value: 'Case Admin rights required' });
        }
        const count = body.jFiles.length + body.jFolders.length;
        if (count < 1 || count > UPDATE_DETAILS_MAX) {
            throw new BadRequestException({ msg: -1, value: `Send between 1 and ${UPDATE_DETAILS_MAX} rows at a time.` });
        }
        const files = body.jFiles.map(f => f.nBundledetailid.toLowerCase());
        const folders = body.jFolders.map(f => f.nBundleid.toLowerCase());
        if (new Set(files).size !== files.length || new Set(folders).size !== folders.length) {
            throw new BadRequestException({ msg: -1, value: 'The same file or folder is listed more than once.' });
        }
        const pick = (f: updateDetailsFile) => {
            const out: Record<string, string> = { nBundledetailid: f.nBundledetailid };
            for (const k of ['cTab', 'cFilename', 'cExhibitno', 'dIntrestDt', 'cDescription', 'cAuthor'] as const) if (typeof f[k] === 'string') out[k] = f[k];
            return out;
        };
        const res = await this.db.executeRef('admin_update_bundle_details', {
            nCaseid: body.nCaseid,
            nSectionid: body.nSectionid,
            nMasterid: body.nMasterid,
            cSource: body.cSource ?? null,
            jFiles: body.jFiles.map(pick),
            jFolders: body.jFolders.map(f => ({ nBundleid: f.nBundleid, cBundletag: f.cBundletag })),
        });
        const row = res.success ? res.data?.[0]?.[0] : null;
        return row ?? { msg: -1, value: 'Failed to save the changes' };
    }


    /**
     * Admin > Case > Documents "Arrange sub-folders" and "Number tabs below this folder" (plan
     * qa-reports/tab-reference-assign-2026-12-14, migration 2026-12-14_folder_order_autotab): only a super admin or an
     * admin of this case may; the procedure checks it again with the section and the folder, and answers msg 1 or msg -1
     * with the reason. `failed` is the answer when the call itself fails.
     */
    private async adminDocsProcedure(key: string, params: Record<string, unknown>, isSuperAdmin: boolean, failed: string): Promise<Record<string, unknown>> {
        const nCaseid = params['nCaseid'] as string;
        const nMasterid = params['nMasterid'] as string | undefined;
        if (!isSuperAdmin && !(nMasterid && await isCaseAdmin(this.db, nCaseid, nMasterid))) {
            throw new ForbiddenException({ msg: -1, value: 'Case Admin rights required' });
        }
        const res = await this.db.executeRef(key, params);
        const row = res.success ? res.data?.[0]?.[0] : null;
        return row ?? { msg: -1, value: failed };
    }

    private folderOrderParams(body: folderOrderReq): Record<string, unknown> {
        return { nCaseid: body.nCaseid, nSectionid: body.nSectionid, nParentBundleid: body.nParentBundleid ?? null, nMasterid: body.nMasterid };
    }

    /** The options given, and only those: a value left out takes et_autotab_request's default. */
    private autotabParams(body: autotabPreviewReq): Record<string, unknown> {
        const out: Record<string, unknown> = { nCaseid: body.nCaseid, nSectionid: body.nSectionid, nBundleid: body.nBundleid, nMasterid: body.nMasterid };
        for (const k of ['cStart', 'cSeparator', 'cCover', 'cFiles', 'cScope', 'bFolderRefs', 'cStyle', 'cLevels'] as const) {
            if (body[k] !== undefined) out[k] = body[k];
        }
        return out;
    }

    /** GET bundles-creations/folderorder: the sub-folders of one folder in their order (saved order, else smart A-Z). */
    async folderOrder(query: folderOrderReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        return this.adminDocsProcedure('admin_folder_order_get', this.folderOrderParams(query), isSuperAdmin, 'Failed to read the folder order');
    }

    /** POST bundles-creations/folderorder: save the order of the sub-folders (exactly the current ones, each once). */
    async saveFolderOrder(body: folderOrderSaveReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        const ids = body.jOrder.map(i => i.toLowerCase());
        if (new Set(ids).size !== ids.length) {
            throw new BadRequestException({ msg: -1, value: 'The same folder is listed more than once.' });
        }
        return this.adminDocsProcedure('admin_folder_order_save', { ...this.folderOrderParams(body), jOrder: body.jOrder }, isSuperAdmin, 'Failed to save the folder order');
    }

    /** POST bundles-creations/folderorder/reset: back to smart A-Z (the saved order is kept, switched off, and logged). */
    async resetFolderOrder(body: folderOrderReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        return this.adminDocsProcedure('admin_folder_order_reset', this.folderOrderParams(body), isSuperAdmin, 'Failed to reset the folder order');
    }

    /** POST bundles-creations/autotab/preview: the new tab of every file and folder below the folder; nothing saved. */
    async autotabPreview(body: autotabPreviewReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        return this.adminDocsProcedure('admin_autotab_preview', this.autotabParams(body), isSuperAdmin, 'Failed to prepare the numbering');
    }

    /** POST bundles-creations/autotab/apply: saves the preview with this fingerprint, only if it is still exactly that. */
    async autotabApply(body: autotabApplyReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        return this.adminDocsProcedure('admin_autotab_apply',
            { ...this.autotabParams(body), cFingerprint: body.cFingerprint, cSource: body.cSource ?? null }, isSuperAdmin, 'Failed to save the tabs');
    }

    /**
     * POST bundles-creations/autotab/start (R2, owner 2026-12-14): the start the dialog fills in for one folder (read
     * only): its last numbering's start while its reference still begins with it, else worked out from the reference.
     */
    async autotabStart(body: autotabStartReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        return this.adminDocsProcedure('admin_autotab_start',
            { nCaseid: body.nCaseid, nSectionid: body.nSectionid, nBundleid: body.nBundleid, nMasterid: body.nMasterid },
            isSuperAdmin, 'Failed to read the start');
    }

    /** POST bundles-creations/autotab/undo: puts back the old tabs and references of one run, if nothing changed since. */
    async autotabUndo(body: autotabUndoReq, isSuperAdmin: boolean): Promise<Record<string, unknown>> {
        return this.adminDocsProcedure('admin_autotab_undo',
            { nCaseid: body.nCaseid, nRunid: body.nRunid, nMasterid: body.nMasterid }, isSuperAdmin, 'Failed to undo the numbering');
    }


    /**
     * Admin > Case > Documents "Move to": files and folders to a folder of the same case. Only a super admin or an admin
     * of this case may; et_admin_move_bundles checks it again, keeps everything in the case, moves whole trees, refuses
     * same names and never widens access. Unlike the legacy cutbundles it trusts nothing from the caller.
     */
    async moveFiles(body: moveCopyFilesReq, isSuperAdmin: boolean): Promise<updateBundleRes> {
        await this.assertMoveCopy(body, isSuperAdmin);
        const res = await this.db.executeRef('admin_move_bundles', this.moveCopyParams(body));
        const row = res.success ? res.data?.[0]?.[0] : null;
        return row ?? { msg: -1, value: 'Failed to move' };
    }

    /**
     * Admin > Case > Documents "Copy to": same checks as moveFiles (et_admin_copy_bundles), then the stored files are
     * copied by the existing copy-files queue. The copies exist in the list at once; their files follow.
     */
    async copyFiles(body: moveCopyFilesReq, isSuperAdmin: boolean): Promise<updateBundleRes> {
        await this.assertMoveCopy(body, isSuperAdmin);
        const res = await this.db.executeRef('admin_copy_bundles', this.moveCopyParams(body));
        const row = res.success ? res.data?.[0]?.[0] : null;
        if (!row) return { msg: -1, value: 'Failed to copy' };
        if (row.msg !== 1) return row;
        const { jCopyFiles, ...answer } = row;
        const files = Array.isArray(jCopyFiles) ? jCopyFiles : [];
        if (files.length) {
            try {
                await this.copyFileQueue.add({ jFiles: files }, { removeOnComplete: true, removeOnFail: false, timeout: 1000 * 60 * 60, attempts: 3, backoff: 1000 * 60 * 5 });
            } catch (error) {
                // The rows are saved; the files can be copied again from CopyFileLog. Say so instead of hiding it.
                this.logService.error(`copyfiles: queue add failed for ${files.length} file(s): ${(error as Error)?.message}`, 'copyfile');
                return { ...answer, msg: 1, value: 'Copied, but the files could not be queued for copying. Tell support.' };
            }
        }
        return answer;
    }

    private async assertMoveCopy(body: moveCopyFilesReq, isSuperAdmin: boolean): Promise<void> {
        if (!isSuperAdmin && !(body.nMasterid && await isCaseAdmin(this.db, body.nCaseid, body.nMasterid))) {
            throw new ForbiddenException({ msg: -1, value: 'Case Admin rights required' });
        }
        const count = body.jFolders.length + body.jFiles.length;
        if (count < 1 || count > MOVE_COPY_MAX) {
            throw new BadRequestException({ msg: -1, value: `Pick between 1 and ${MOVE_COPY_MAX} files or folders at a time.` });
        }
        for (const list of [body.jFolders, body.jFiles]) {
            const ids = list.map(id => id.toLowerCase());
            if (new Set(ids).size !== ids.length) {
                throw new BadRequestException({ msg: -1, value: 'The same file or folder is listed more than once.' });
            }
        }
    }

    private moveCopyParams(body: moveCopyFilesReq): Record<string, unknown> {
        return {
            nMasterid: body.nMasterid,
            nCaseid: body.nCaseid,
            nToSectionid: body.nToSectionid,
            nToBundleid: body.nToBundleid ?? null,
            jFolders: body.jFolders,
            jFiles: body.jFiles,
        };
    }


    async getRecentFile(body: recentFileReq, isAdmin = false): Promise<recentFileRes> {
        let res = await this.db.executeRef('recent_files', body);
        if (res.success) {
            // Task 31 fix round 2 (out of scope 2): only documents of cases the caller is on (recent-files-gate.ts).
            return await filterRecentFiles(this.db, res.data[0], body?.nMasterid, isAdmin);
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async clearRecent(body: deleteRecentReq): Promise<deleteRecentRes> {
        let res = await this.db.executeRef('clearrecent', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }


    async getBundletag(body: BundletagReq): Promise<BundletagRes> {
        let res = await this.db.executeRef('navigate_bundletags', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getBundletab(body: BundletabReq): Promise<BundletabRes> {
        let res = await this.db.executeRef('navigate_bundletabs', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async getUploadSections(body: SectionReq): Promise<SectionRes> {
        body["ref"] = 2;
        let res = await this.db.executeRef('upload_sections', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async userSectionBuilder(body: UserSectionBuildReq): Promise<SectionBuildRes> {
        // The case must exist and the caller be on it, before et_user_sectionbuilder writes anything.
        await assertCanCreateUserSection(this.db, body.nMasterid, body.nCaseid);
        let res = await this.db.executeRef('user_sectionbuilder', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }

    async checkissuetag(body: checkIssuetagReq): Promise<any> {
        let res = await this.db.executeRef('bundle_is_issuetag', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }

    async getdisplaycontact(body: displayReq): Promise<any> {
        let res = await this.db.executeRef('displaycontact', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }

    async getdisplaytags(body: displayReq): Promise<any> {
        let res = await this.db.executeRef('displaytag', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }

    async getdisplayissue(body: displayReq): Promise<any> {
        let res = await this.db.executeRef('displayissue', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }


    async getdisplayfiles(body: displayFilesReq): Promise<any> {
        let res = await this.db.executeRef('displayfiles', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }


    async getfilelinks(body: FileLinkReq): Promise<any> {
        body["ref"] = 2;
        let res = await this.db.executeRef('get_bundle_links', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }


    async getBundleparentIds(body: BundleUploadReq): Promise<any> {
        let res = await this.db.executeRef('bundle_parentids', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async sendNotification(nMasterid: any, nCaseid: any, status: boolean, nBundledetailid?: number) {
        if (!nCaseid) return;
        this.logService.info(`Notification send for ${nCaseid}`, `coreapi/notification`);
        try {
            const users = await this.getUploadUser(nCaseid);
            if (users?.length) {
                users.forEach(a => {
                    a.cTitle = `File/folder deleted ${status ? 'successful' : 'failed'} `;
                    a.cMsg = `File/folder deleted ${status ? 'successful' : 'failed'} | Case no. ${a.cCaseno}`;
                    a.nRefuserid = nMasterid;
                    this.utility.emit(a, `notification`);
                })
            }
        } catch (error) {
            console.log(error);
        }
    }


    async getUploadUser(nCaseid: number): Promise<any[]> {
        try {
            let res = await this.db.executeRef('notifications_caseusers', { nCaseid: nCaseid })
            if (res.success) {
                return res.data[0];
            } else {
                return [];
            };
        } catch (error) {
        }
    }

    async getSharesUsers(body: linkexplorerReq): Promise<any[]> {
        let res = await this.db.executeRef('location_shared_user_from', body);
        if (res.success) {
            return res.data[0];
        } else {
            return [{ msg: -1, value: 'Failed to fetch', error: res.error }]
        }
    }


    async share_sectionbundle(body: shareSectionbundleReq): Promise<any> {
        const requests = this.expandShareSectionBundleRequests(body);
        let firstResponse: any = null;
        const notices: { request: shareSectionbundleReq; added: string[] }[] = [];
        const locked = await this.db.rowQuery(`SELECT "nSectionid" FROM public."SectionMaster"
          WHERE "nSectionid"=$1::uuid FOR UPDATE`, [body.nSectionid]);
        if (!locked.success) return { msg: -1, value: 'Failed to fetch', error: locked.error };

        for (let index = 0; index < requests.length; index++) {
            const req = requests[index];
            const prior = await this.db.rowQuery(`SELECT "nUserid"::text AS "nUserid" FROM public."BDShare"
              WHERE "nSectionid"=$1::uuid AND "nBundleid" IS NOT DISTINCT FROM $2::uuid
                AND "nBundledetailid" IS NOT DISTINCT FROM $3::uuid AND "nMasterid"=$4::uuid
                AND (NOT $5::boolean OR coalesce("bIsannotation",false))`, [
                req.nSectionid, this.nullableUuid(req.nBundleid), this.nullableUuid(req.nBundledetailid), req.nMasterid, !!req.bIsannotation,
            ]);
            if (!prior.success) return { msg: -1, value: 'Failed to fetch', error: prior.error };
            const res = await this.executeShareSectionBundle(req);
            if (!this.isShareSectionBundleSuccess(res)) return res;

            const reconcile = await this.reconcileShareSectionBundleRecipients(req);
            if (!reconcile.success) {
                return { msg: -1, value: 'Failed to fetch', error: reconcile.error };
            }

            firstResponse ??= res;
            if (body.bIsalert) notices.push({ request: req, added: addedShareRecipients(
                new Set((prior.data ?? []).map(row => String(row.nUserid).toLowerCase())), this.shareUserIds(req), req.nMasterid,
            ) });
        }

        // Announce only after every share and its mirror succeeded. One notice per recipient in a bulk operation.
        const notified = new Set<string>();
        for (const notice of notices) {
            const recipients = notice.added.filter(id => !notified.has(id));
            if (!recipients.length) continue;
            const req = notice.request;
            const target = this.nullableUuid(req.nBundledetailid)
                ? { type: 'document', documentId: req.nBundledetailid }
                : { type: 'evidence', sectionId: req.nSectionid, ...(this.nullableUuid(req.nBundleid) ? { folderId: req.nBundleid } : {}) };
            const audience = await this.db.rowQuery(`SELECT DISTINCT u."nUserid",u."cToken",s."nCaseid"
              FROM public."SectionMaster" s JOIN public."TeamRelation" t ON t."nCaseid"=s."nCaseid" AND t."cStatus"='A'
              JOIN public."UserMaster" u ON u."nUserid"=t."nUserid"
              WHERE s."nSectionid"=$1::uuid AND u."nUserid"=ANY($2::uuid[])
                AND public.nt_resolve_target(u."nUserid",$3::jsonb,s."nCaseid") IS NOT NULL`, [req.nSectionid, recipients, JSON.stringify(target)]);
            if (audience.success) {
                this.emitShareNotifications((audience.data ?? []).map(row => ({ ...row, jTarget: { ...target, caseId: row.nCaseid } })), req);
                for (const row of audience.data ?? []) notified.add(String(row.nUserid).toLowerCase());
            }
        }

        return firstResponse ?? { msg: 1, value: 'Shared successfully' };
    }

    private async executeShareSectionBundle(body: shareSectionbundleReq): Promise<any> {
        if (this.shouldUseDirectFileShare(body)) {
            return await this.executeDirectFileShare(body);
        }

        let res = await this.db.executeRef('share_sectionbundle', body);
        if (res.success) {
            // A refusal row (msg -1, 2026-09-23 sec guard) shared nothing, so it must not notify anyone
            // (the direct-file path returns before its notifications too).
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    private shouldUseDirectFileShare(body: shareSectionbundleReq): boolean {
        return !!body?.bIsannotation && !!this.nullableUuid(body?.nBundledetailid);
    }

    private async executeDirectFileShare(body: shareSectionbundleReq): Promise<any> {
        const nSectionid = this.nullableUuid(body?.nSectionid);
        const nBundleid = this.nullableUuid(body?.nBundleid);
        const nBundledetailid = this.nullableUuid(body?.nBundledetailid);
        const nMasterid = this.nullableUuid(body?.nMasterid);
        if (!nSectionid || !nBundledetailid || !nMasterid) {
            return { msg: -1, value: 'Failed to fetch', error: 'Missing file share target' };
        }

        // 2026-09-23 sec: this path never reaches et_share_sectionbundle, so it applies that SP's guard itself
        // (and refuses with the SP's refusal row) before anything is written.
        const guard = await this.canShareSectionDocument(nSectionid, nBundledetailid, nMasterid);
        if (!guard.success) return { msg: -1, value: 'Failed to fetch', error: guard.error };
        if (!guard.allowed) {
            return { msg: -1, value: 'You are not authorized to share from this section', bIsalert: !!body?.bIsalert };
        }

        const users = this.shareUserIds(body);
        const sql = `
WITH target_users AS (
    SELECT DISTINCT unnest($5::uuid[]) AS "nUserid"
),
inserted_share AS (
    INSERT INTO "BDShare" ("nSectionid", "nBundleid", "nBundledetailid", "nUserid", "nMasterid", "bIsannotation")
    SELECT $1::uuid, $2::uuid, $3::uuid, tu."nUserid", $4::uuid, $6::boolean
    FROM target_users tu
    WHERE NOT EXISTS (
        SELECT 1
        FROM "BDShare" bs
        WHERE bs."nSectionid" = $1::uuid
          AND bs."nBundleid" IS NOT DISTINCT FROM $2::uuid
          AND bs."nBundledetailid" = $3::uuid
          AND bs."nUserid" = tu."nUserid"
          AND bs."nMasterid" = $4::uuid
    )
    RETURNING "nUserid"
),
updated_share AS (
    UPDATE "BDShare" bs
       SET "bIsannotation" = $6::boolean,
           "dUpdateDt" = now()
    FROM target_users tu
    WHERE bs."nSectionid" = $1::uuid
      AND bs."nBundleid" IS NOT DISTINCT FROM $2::uuid
      AND bs."nBundledetailid" = $3::uuid
      AND bs."nUserid" = tu."nUserid"
      AND bs."nMasterid" = $4::uuid
      AND bs."bIsannotation" IS DISTINCT FROM $6::boolean
    RETURNING bs."nUserid"
),
inserted_fact_shares AS (
    INSERT INTO "FMShared" ("nFSid", "nUserid")
    SELECT fm."nFSid", tu."nUserid"
    FROM "FactMaster" fm
    CROSS JOIN target_users tu
    WHERE $6::boolean
      AND fm."nBundledetailid" = $3::uuid
      AND fm."nUserid" = $4::uuid
    ON CONFLICT ("nFSid", "nUserid") DO NOTHING
    RETURNING "nUserid"
),
inserted_doc_shares AS (
    INSERT INTO "DMShared" ("nDocid", "nUserid")
    SELECT dm."nDocid", tu."nUserid"
    FROM "DocMaster" dm
    CROSS JOIN target_users tu
    WHERE $6::boolean
      AND dm."nBundledetailid" = $3::uuid
      AND dm."nUserid" = $4::uuid
      AND NOT EXISTS (
          SELECT 1
          FROM "DMShared" dms
          WHERE dms."nDocid" = dm."nDocid"
            AND dms."nUserid" = tu."nUserid"
      )
    RETURNING "nUserid"
),
owner_name AS (
    SELECT "cFname" || ' ' || COALESCE("cLname", '') AS username
    FROM "UserMaster"
    WHERE "nUserid" = $4::uuid
)
SELECT DISTINCT
    1 AS msg,
    'Shared successfully' AS value,
    $7::boolean AS "bIsalert",
    u."nUserid",
    c."nCaseid",
    'Shared ' || sh."cFolder" AS "cTitle",
    u."cToken",
    COALESCE(o.username, 'A teammate') || ' Shared ' || COALESCE(bd."cFilename", 'a document') || ' With you | Case no. ' || c."cCaseno" AS "cMsg"
FROM target_users tu
JOIN "SectionMaster" sh ON sh."nSectionid" = $1::uuid
JOIN "CaseMaster" c ON c."nCaseid" = sh."nCaseid"
JOIN "UserMaster" u ON u."nUserid" = tu."nUserid"
LEFT JOIN "BundleDetail" bd ON bd."nSectionid" = sh."nSectionid" AND bd."nBundledetailid" = $3::uuid
LEFT JOIN owner_name o ON TRUE
WHERE $7::boolean;
`;

        const res = await this.db.rowQuery(sql, [
            nSectionid,
            nBundleid,
            nBundledetailid,
            nMasterid,
            users,
            !!body?.bIsannotation,
            !!body?.bIsalert,
        ]);

        if (!res.success) return { msg: -1, value: 'Failed to fetch', error: res.error };
        return res.data?.[0] ?? { msg: 1, value: 'Shared successfully', bIsalert: !!body?.bIsalert };
    }

    /**
     * Same rule as et_share_sectionbundle (assets/sql-migrations/2026-09-23_sec_share_sectionbundle_owner):
     * the caller (nMasterid, set from the JWT) must be a global admin or an ACTIVE member of the section's case
     * (TeamRelation cStatus 'A': Task 30 R1, an inactive row is no membership), and the document must belong to that same case (BundleDetail -> SectionMaster."nCaseid").
     * Without it a user could list any case's document under a section of his own and copy it to recipients.
     */
    private async canShareSectionDocument(nSectionid: string, nBundledetailid: string, nMasterid: string): Promise<{ success: boolean; allowed: boolean; error?: unknown }> {
        const sql = `
SELECT (
    EXISTS (
        SELECT 1
        FROM "UserMaster" su
        WHERE su."nUserid" = $3::uuid
          AND su."isAdmin" = true
    )
    OR EXISTS (
        SELECT 1
        FROM "SectionMaster" ssm
        JOIN "TeamRelation" tr ON tr."nCaseid" = ssm."nCaseid" AND tr."cStatus" = 'A'
        WHERE ssm."nSectionid" = $1::uuid
          AND tr."nUserid" = $3::uuid
    )
) AND EXISTS (
    SELECT 1
    FROM "BundleDetail" sbd
    JOIN "SectionMaster" sds ON sds."nSectionid" = sbd."nSectionid"
    JOIN "SectionMaster" ssm ON ssm."nSectionid" = $1::uuid
    WHERE sbd."nBundledetailid" = $2::uuid
      AND sds."nCaseid" = ssm."nCaseid"
) AS "bAllowed";
`;

        const res = await this.db.rowQuery(sql, [nSectionid, nBundledetailid, nMasterid]);
        if (!res.success) return { success: false, allowed: false, error: res.error };
        return { success: true, allowed: res.data?.[0]?.bAllowed === true };
    }

    private emitShareNotifications(users: any[] | undefined, body: shareSectionbundleReq): void {
        try {
            if (users?.length) {
                users.forEach(a => {
                    let data = {
                        nUserid: a['nUserid'], nCaseid: a['nCaseid'], cTitle: a['cTitle'], cToken: a['cToken'], cMsg: a['cMsg'],
                        nRefuserid: body.nMasterid, cType: 'CS', jTarget: a.jTarget,
                        nBundledetailid: this.nullableUuid(body.nBundledetailid), nSectionid: body.nSectionid, nBundleid: this.nullableUuid(body.nBundleid),
                        cEventKey: a.cEventKey,
                    };
                    this.utility.emit(data, `notification`);
                })
            }
        } catch (error) {

        }
    }

    private expandShareSectionBundleRequests(body: shareSectionbundleReq): shareSectionbundleReq[] {
        const items = this.shareSectionBundleItems(body);
        return items.map((item, index) => ({
            ...body,
            nBundleid: item.nBundleid,
            nBundledetailid: item.nBundledetailid,
            jShareids: [],
            // Bulk expansion would otherwise send one notification per selected row.
            bIsalert: index === 0 ? body.bIsalert : false,
        }));
    }

    private shareSectionBundleItems(body: shareSectionbundleReq): { nBundleid: string | null; nBundledetailid: string | null }[] {
        const shareids = Array.isArray(body?.jShareids) ? body.jShareids : [];
        if (shareids.length) {
            return shareids
                .map(item => {
                    if (Array.isArray(item)) {
                        return {
                            nBundleid: this.nullableUuid(item[0]),
                            nBundledetailid: this.nullableUuid(item[1]),
                        };
                    }
                    return {
                        nBundleid: this.nullableUuid(item?.nBundleid),
                        nBundledetailid: this.nullableUuid(item?.nBundledetailid),
                    };
                })
                .filter(item => item.nBundleid || item.nBundledetailid);
        }

        return [{
            nBundleid: this.nullableUuid(body?.nBundleid),
            nBundledetailid: this.nullableUuid(body?.nBundledetailid),
        }];
    }

    private nullableUuid(value: unknown): string | null {
        const text = String(value ?? '').trim();
        if (!text || text === '0' || text === '00000000-0000-0000-0000-000000000000') return null;
        return text;
    }

    private shareUserIds(body: shareSectionbundleReq): string[] {
        if (Array.isArray(body?.jUsers)) return body.jUsers.map(id => String(id)).filter(Boolean);
        if (typeof body?.jUsers === 'string') {
            try {
                const parsed = JSON.parse(body.jUsers);
                return Array.isArray(parsed) ? parsed.map(id => String(id)).filter(Boolean) : [];
            } catch {
                return [];
            }
        }
        return [];
    }

    private isShareSectionBundleSuccess(res: any): boolean {
        return res?.msg === 1 || res?.msg === undefined;
    }

    private async reconcileShareSectionBundleRecipients(body: shareSectionbundleReq): Promise<{ success: boolean; error?: unknown }> {
        const nSectionid = this.nullableUuid(body?.nSectionid);
        const nMasterid = this.nullableUuid(body?.nMasterid);
        if (!nSectionid || !nMasterid) return { success: true };

        const nBundleid = this.nullableUuid(body?.nBundleid);
        const nBundledetailid = this.nullableUuid(body?.nBundledetailid);
        const selectedUsers = this.shareUserIds(body);

        const sql = `
WITH RECURSIVE target_bundles AS (
    SELECT $3::uuid AS "nBundleid"
    WHERE $3::uuid IS NOT NULL

    UNION ALL

    SELECT bm."nBundleid"
    FROM "BundleMaster" bm
    JOIN target_bundles tb ON bm."nParentBundleid" = tb."nBundleid"
    WHERE bm."nSectionid" = $1::uuid
),
target_details AS (
    SELECT $4::uuid AS "nBundledetailid"
    WHERE $4::uuid IS NOT NULL

    UNION

    SELECT ba."nBundledetailid"
    FROM "BDAssignment" ba
    WHERE $4::uuid IS NULL
      AND ba."nSectionid" = $1::uuid
      AND ba."nBundledetailid" IS NOT NULL
      AND (
          $3::uuid IS NULL
          OR ba."nBundleid" IN (SELECT "nBundleid" FROM target_bundles)
      )
),
removed_users AS (
    SELECT DISTINCT bs."nUserid"
    FROM "BDShare" bs
    WHERE bs."nSectionid" = $1::uuid
      AND bs."nMasterid" = $2::uuid
      AND NOT (bs."nUserid" = ANY($5::uuid[]))
      AND (
          ($3::uuid IS NULL AND $4::uuid IS NULL)
          OR ($4::uuid IS NOT NULL AND bs."nBundledetailid" = $4::uuid AND bs."nBundleid" IS NOT DISTINCT FROM $3::uuid)
          OR ($4::uuid IS NULL AND $3::uuid IS NOT NULL AND bs."nBundleid" IN (SELECT "nBundleid" FROM target_bundles))
      )
),
deleted_bd AS (
    DELETE FROM "BDShare" bs
    USING removed_users ru
    WHERE bs."nSectionid" = $1::uuid
      AND bs."nMasterid" = $2::uuid
      AND bs."nUserid" = ru."nUserid"
      AND (
          ($3::uuid IS NULL AND $4::uuid IS NULL)
          OR ($4::uuid IS NOT NULL AND bs."nBundledetailid" = $4::uuid AND bs."nBundleid" IS NOT DISTINCT FROM $3::uuid)
          OR ($4::uuid IS NULL AND $3::uuid IS NOT NULL AND bs."nBundleid" IN (SELECT "nBundleid" FROM target_bundles))
      )
    RETURNING bs."nUserid"
),
deleted_fm AS (
    DELETE FROM "FMShared" fms
    USING "FactMaster" fm, removed_users ru
    WHERE fms."nFSid" = fm."nFSid"
      AND fms."nUserid" = ru."nUserid"
      AND fm."nUserid" = $2::uuid
      AND fm."nBundledetailid" IN (SELECT "nBundledetailid" FROM target_details)
    RETURNING 1
),
deleted_dm AS (
    DELETE FROM "DMShared" dms
    USING "DocMaster" dm, removed_users ru
    WHERE dms."nDocid" = dm."nDocid"
      AND dms."nUserid" = ru."nUserid"
      AND dm."nUserid" = $2::uuid
      AND dm."nBundledetailid" IN (SELECT "nBundledetailid" FROM target_details)
    RETURNING 1
)
SELECT
    (SELECT count(*) FROM deleted_bd)::int AS "removedShares",
    (SELECT count(*) FROM deleted_fm)::int AS "removedFactShares",
    (SELECT count(*) FROM deleted_dm)::int AS "removedDocShares";
`;

        return await this.db.rowQuery(sql, [nSectionid, nMasterid, nBundleid, nBundledetailid, selectedUsers]);
    }

    async getBundleSharesUsers(body: getbundleSharedReq): Promise<any[]> {
        let res = await this.db.executeRef('share_get_bundleusers', body);
        if (res.success) {
            return res.data[0];
        } else {
            return [{ msg: -1, value: 'Failed to fetch', error: res.error }]
        }
    }


    async getSharesUsers_by_bundle(body: shareUserbundleReq): Promise<any[]> {
        let res = await this.db.executeRef('share_users_by_bid', body);
        if (res.success) {
            return res.data[0];
        } else {
            return [{ msg: -1, value: 'Failed to fetch', error: res.error }]
        }
    }


    async getBundleShares(body: getbundleSharedReq): Promise<any[]> {
        // Incoming shares ("Shared by <owner>" groups). The legacy SP
        // et_share_get_bundles filtered `"nBundledetailid" IS NULL`, so it only
        // ever returned WHOLE-FOLDER shares — single-document (file-level) shares
        // were silently dropped and the recipient's group showed empty. This
        // inline query mirrors the outgoing read (getOutgoingBundleShares): it
        // seeds on EVERY bundle-level BDShare row for this (case, recipient,
        // owner) and returns per-bundle `bWholeFolderShared` +
        // `jSharedBundledetailids` so the client can scope the doc list to the
        // shared files. The section passed by getbundlesharedusers is the
        // owner's Team Folder section, while BDShare retains the original
        // source section, so the lookup must use their shared case rather than
        // require the section ids to be equal. Params: $1 owner Team Folder
        // section, $2 recipient (nMasterid, injected from the JWT), $3 owner
        // (nUserid).
        if (!body?.nSectionid || !body?.nMasterid || !body?.nUserid) return [];

        const sql = `
WITH input AS (
    SELECT
        $1::uuid AS "nSectionid",
        $2::uuid AS "nRecipientid",
        $3::uuid AS "nOwnerid"
),
case_scope AS (
    SELECT sm."nCaseid"
    FROM "SectionMaster" sm
    JOIN input i ON i."nSectionid" = sm."nSectionid"
),
share_rows AS (
    SELECT bs."nSectionid", bs."nBundleid", bs."nBundledetailid"
    FROM "BDShare" bs
    JOIN "SectionMaster" sm ON sm."nSectionid" = bs."nSectionid"
    JOIN case_scope cs ON cs."nCaseid" = sm."nCaseid"
    JOIN input i ON i."nRecipientid" = bs."nUserid" AND i."nOwnerid" = bs."nMasterid"
    WHERE bs."nBundleid" IS NOT NULL
),
share_meta AS (
    SELECT
        sr."nSectionid",
        sr."nBundleid",
        bool_or(sr."nBundledetailid" IS NULL) AS "bWholeFolderShared",
        COALESCE(
            jsonb_agg(DISTINCT sr."nBundledetailid") FILTER (WHERE sr."nBundledetailid" IS NOT NULL),
            '[]'::jsonb
        ) AS "jSharedBundledetailids"
    FROM share_rows sr
    GROUP BY sr."nSectionid", sr."nBundleid"
)
SELECT
    row_number() OVER (
        ORDER BY
            substring(b."cBundletag", '\\D+'),
            substring(b."cBundletag", '\\d+')::numeric,
            b."cBundletag",
            substring(b."cBundlename", '\\D+'),
            substring(b."cBundlename", '\\d+')::numeric,
            b."cBundlename"
    ) AS serial,
    b."nBundleid",
    CASE WHEN b."nParentBundleid" IS NULL THEN NULL ELSE b."nParentBundleid" END AS "nParentBundleid",
    b."cBundlename",
    b."cBundletag",
    b."nSectionid",
    $3::uuid AS "nSharedOwnerid",
    COALESCE(sm."bWholeFolderShared", FALSE) AS "bWholeFolderShared",
    COALESCE(sm."jSharedBundledetailids", '[]'::jsonb) AS "jSharedBundledetailids"
FROM "BundleMaster" b
JOIN share_meta sm ON sm."nSectionid" = b."nSectionid" AND sm."nBundleid" = b."nBundleid"
ORDER BY serial;
`;

        const res = await this.db.rowQuery(sql, [body.nSectionid, body.nMasterid, body.nUserid]);
        if (res.success) {
            return res.data;
        } else {
            return [{ msg: -1, value: 'Failed to fetch', error: res.error }]
        }
    }

    async getOutgoingBundleShares(body: getbundleSharedReq): Promise<any[]> {
        if (!body?.nSectionid || !body?.nMasterid) return [];

        const sql = `
WITH RECURSIVE input AS (
    SELECT $1::uuid AS "nSectionid", $2::uuid AS "nMasterid"
),
case_scope AS (
    SELECT sm."nCaseid"
    FROM "SectionMaster" sm
    JOIN input i ON i."nSectionid" = sm."nSectionid"
),
share_rows AS (
    SELECT bs."nSectionid", bs."nBundleid", bs."nBundledetailid"
    FROM "BDShare" bs
    JOIN "SectionMaster" sm ON sm."nSectionid" = bs."nSectionid"
    JOIN case_scope cs ON cs."nCaseid" = sm."nCaseid"
    JOIN input i ON i."nMasterid" = bs."nMasterid"
    WHERE bs."nBundleid" IS NOT NULL
),
seed_bundles AS (
    SELECT DISTINCT "nSectionid", "nBundleid"
    FROM share_rows
),
bundle_tree AS (
    SELECT bm."nSectionid", bm."nBundleid", bm."nParentBundleid", bm."cBundlename", bm."cBundletag"
    FROM "BundleMaster" bm
    JOIN seed_bundles s ON s."nSectionid" = bm."nSectionid" AND s."nBundleid" = bm."nBundleid"

    UNION

    SELECT parent."nSectionid", parent."nBundleid", parent."nParentBundleid", parent."cBundlename", parent."cBundletag"
    FROM "BundleMaster" parent
    JOIN bundle_tree child ON child."nSectionid" = parent."nSectionid" AND child."nParentBundleid" = parent."nBundleid"
),
share_meta AS (
    SELECT
        sr."nSectionid",
        sr."nBundleid",
        bool_or(sr."nBundledetailid" IS NULL) AS "bWholeFolderShared",
        COALESCE(
            jsonb_agg(DISTINCT sr."nBundledetailid") FILTER (WHERE sr."nBundledetailid" IS NOT NULL),
            '[]'::jsonb
        ) AS "jSharedBundledetailids"
    FROM share_rows sr
    GROUP BY sr."nSectionid", sr."nBundleid"
)
SELECT
    row_number() OVER (
        ORDER BY
            bt."nSectionid",
            substring(bt."cBundletag", '\\D+'),
            substring(bt."cBundletag", '\\d+')::numeric,
            bt."cBundletag",
            substring(bt."cBundlename", '\\D+'),
            substring(bt."cBundlename", '\\d+')::numeric,
            bt."cBundlename"
    ) AS serial,
    bt."nBundleid",
    CASE WHEN bt."nParentBundleid" IS NULL THEN NULL ELSE bt."nParentBundleid" END AS "nParentBundleid",
    bt."cBundlename",
    bt."cBundletag",
    bt."nSectionid",
    i."nMasterid" AS "nSharedOwnerid",
    'me' AS "cSharedby",
    TRUE AS "bOutgoingShare",
    COALESCE(sm."bWholeFolderShared", FALSE) AS "bWholeFolderShared",
    COALESCE(sm."jSharedBundledetailids", '[]'::jsonb) AS "jSharedBundledetailids"
FROM bundle_tree bt
CROSS JOIN input i
LEFT JOIN share_meta sm ON sm."nSectionid" = bt."nSectionid" AND sm."nBundleid" = bt."nBundleid"
ORDER BY serial;
`;

        const res = await this.db.rowQuery(sql, [body.nSectionid, body.nMasterid]);
        if (res.success) {
            return res.data;
        } else {
            return [{ msg: -1, value: 'Failed to fetch', error: res.error }]
        }
    }

    async get_fileids(body: getFileids): Promise<any[]> {
        let res = await this.db.executeRef('get_fileids', body);
        if (res.success) {
            return res.data[0];
        } else {
            return [{ msg: -1, value: 'Failed to fetch', error: res.error }]
        }
    }

    async get_filetypes(body: getFiletypes): Promise<any[]> {
        let res = await this.db.executeRef('get_filetypes', body);
        if (res.success) {
            return res.data[0];
        } else {
            return [{ msg: -1, value: 'Failed to fetch', error: res.error }]
        }
    }


    async downloadS_files(body: downloadSFileReq): Promise<downloadSFileRes[]> {
        let res = await this.db.executeRef('download_selected_files', body);
        if (res.success) {
            return res.data[0];
        } else {
            return []
        }
    }

    async downloadChangeSerial(body: downloadChangeSerialReq): Promise<any> {
        let res = await this.db.executeRef('download_update_serial', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1 }
        }
    }


    async insertRecent(body: insertRecentReq, isAdmin = false): Promise<insertRecentRes> {
        // Task 31 fix round 2 (out of scope 2): nBDid must be a document of the case the caller may record (recent-files-gate.ts).
        await assertCanInsertRecent(this.db, body, isAdmin);
        let res = await this.db.executeRef('insert_recent_file', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed ', error: res.error }
        }
    }
}
