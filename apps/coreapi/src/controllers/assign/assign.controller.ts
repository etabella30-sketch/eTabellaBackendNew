import { BadRequestException, Body, Controller, Get, InternalServerErrorException, Post, Query, UseInterceptors } from '@nestjs/common';
import { AssignService } from '../../services/assign/assign.service';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanChangeCaseObjectsAsTeam, assertCanReadCaseObjects, CaseAccessGateService, TeamCaseObjects, teamCaseObjectIds } from '@app/global/case-access';
import { DOCUMENT_SESSION_ASSIGNED_SQL, jsonIdList, TASKS_OWNED_SQL, CaseAccessSessionRoute } from '@app/permissions';
import { AssignBundlesReq, AssignBundlesRes, assigncontactReq, AssignCustomBundlesReq, assignTagReq, assignTaskReq, checkAssignBundleExistsReq, FileMetadataReq, unassignContactReq, unassignTagReq, unassignTaskReq, ViewBundlesReq, ViewContactReq, ViewTaskReq } from '../../interfaces/assign.interface';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { CaseAccessAssignmentRoute } from '@app/permissions';
import { assertCanAssignBundles, customBundleFileIds } from '../../services/assign/assign-bundle-gate';

/** The refusal of an assign write that names a document the caller may not change (Task 26). */
const DOCS_CHANGE_REFUSED = 'You are not permitted to change these documents';
/** The assign reads' existing failure body (AssignService), used when a team look-up failed or jBDids is malformed. */
const FETCH_FAILED = Object.freeze({ msg: -1, value: 'Fatch failed' });

/** An unassign route's jBDids (an array of document ids); anything else is one entry the team rule refuses. */
const idArray = (value: unknown): unknown[] => (Array.isArray(value) ? value : [value]);

@ApiBearerAuth('JWT')
@ApiTags('assign')
@Controller('assign')
export class AssignController {

    // db / gate: Nest injects both (DbService from SharedModule, CaseAccessGateService from CaseAccessModule); the `?`
    // only lets the specs that build the controller by hand leave them out. Without them the file_metadata gate fails closed.
    constructor(private readonly assignService: AssignService,
        private readonly db?: DbService,
        private readonly gate?: CaseAccessGateService) {
    }



    @Post('bundlesassignment')
    async bundlesAssignment(@Body() body: AssignBundlesReq): Promise<AssignBundlesRes> {
        console.log("alok", body);
        // V2 (permission audit 2026-12-08): et_assign_bundles acts on ids alone; the target and every source are checked first.
        await assertCanAssignBundles(this.db, body, 'assign');
        return await this.assignService.bundlesAssignment(body);
    }


    @Post('custombundlesassignment')
    async custombundlesAssignment(@Body() body: AssignCustomBundlesReq): Promise<AssignBundlesRes> {
        // V2: et_assign_custombundles checks nothing and answers each document's storage path.
        await assertCanAssignBundles(this.db, { ...body, jFolders: '{}' }, 'assign', customBundleFileIds(body?.jFiles));
        return await this.assignService.custombundlesAssignment(body);
    }

    @Post('bundlesunassignment')
    async bundlesUnAssignment(@Body() body: AssignBundlesReq): Promise<AssignBundlesRes> {
        // V18: et_unassign_bundles deletes the named folders of whatever section it is given, the master bundle included.
        await assertCanAssignBundles(this.db, body, 'unassign');
        return await this.assignService.bundlesUnAssignment(body);
    }


    @Post('assignContact')
    @UseInterceptors(LogInterceptor)
    @ApiId(59)
    @CaseAccessAssignmentRoute('own rows of documents: the B1 own-work rule decides (teamCaseObjectIds / assertCanChangeCaseObjectsAsTeam)')
    async assignContact(@Body() body: assigncontactReq): Promise<any> {
        await this.assertCanChangeDocs(body?.nMasterid, jsonIdList(body?.jFiles) ?? [body?.jFiles]);
        return await this.assignService.assignContact(body);
    }


    @Post('assigntask')
    @UseInterceptors(LogInterceptor)
    @ApiId(84)
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async assigntask(@Body() body: assignTaskReq): Promise<any> {
        return await this.assignService.assignTask(body);
    }
    @Post('assigntag')
    @UseInterceptors(LogInterceptor)
    @ApiId(64)
    @CaseAccessAssignmentRoute('own rows of documents: the B1 own-work rule decides (teamCaseObjectIds / assertCanChangeCaseObjectsAsTeam)')
    async assigtag(@Body() body: assignTagReq): Promise<any> {
        await this.assertCanChangeDocs(body?.nMasterid, jsonIdList(body?.jFiles) ?? [body?.jFiles]);
        return await this.assignService.assignTag(body);
    }

    @Post('unassigntag')
    @UseInterceptors(LogInterceptor)
    @ApiId(83)
    @CaseAccessAssignmentRoute('own rows of documents: the B1 own-work rule decides (teamCaseObjectIds / assertCanChangeCaseObjectsAsTeam)')
    async unassigtag(@Body() body: unassignTagReq): Promise<any> {
        await this.assertCanChangeDocs(body?.nMasterid, idArray(body?.jBDids));
        return await this.assignService.unassignTag(body);
    }



    @Post('unassigntask')
    @UseInterceptors(LogInterceptor)
    @ApiId(68)
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async unassigtask(@Body() body: unassignTaskReq): Promise<any> {
        return await this.assignService.unassignTask(body);
    }



    @Post('unassigncontact')
    @UseInterceptors(LogInterceptor)
    @ApiId(82)
    @CaseAccessAssignmentRoute('own rows of documents: the B1 own-work rule decides (teamCaseObjectIds / assertCanChangeCaseObjectsAsTeam)')
    async unassigcontact(@Body() body: unassignContactReq): Promise<any> {
        await this.assertCanChangeDocs(body?.nMasterid, idArray(body?.jBDids));
        return await this.assignService.unassignContact(body);
    }


    @Get('viewcustombundle')
    async viewCustombundle(@Query() query: ViewBundlesReq): Promise<any> {
        return await this.assignService.viewCustombundle(query);
    }


    @Get('viewcontact')
    @CaseAccessAssignmentRoute('own rows of documents: the B1 own-work rule decides (teamCaseObjectIds / assertCanChangeCaseObjectsAsTeam)')
    async viewcontact(@Query() query: ViewContactReq): Promise<any> {
        const docs = await this.readableDocs(query);
        if (docs === 'failed') return { ...FETCH_FAILED };
        if (!docs.kept.length) return [];
        return await this.assignService.viewcontact({ ...query, jBDids: JSON.stringify(docs.kept) });
    }


    @Get('viewTask')
    @CaseAccessAssignmentRoute('own rows of documents: the B1 own-work rule decides (teamCaseObjectIds / assertCanChangeCaseObjectsAsTeam)')
    async viewTask(@Query() query: ViewTaskReq): Promise<any> {
        const docs = await this.readableDocs(query);
        if (docs === 'failed') return { ...FETCH_FAILED };
        // Documents kept as an admin / active member: every task of theirs, as before. Documents kept by the session
        // assignment alone: only the tasks the caller OWNS (not those merely TaskShared with them).
        const own = new Set(docs.ownWork);
        const team = docs.kept.filter((id) => !own.has(id));
        const tasks: any[] = [];
        if (team.length) {
            const rows = await this.assignService.viewtask({ ...query, jBDids: JSON.stringify(team) });
            if (!Array.isArray(rows)) return rows;
            tasks.push(...rows);
        }
        if (own.size) {
            const rows = await this.assignService.viewtask({ ...query, jBDids: JSON.stringify(docs.ownWork) });
            if (!Array.isArray(rows)) return rows;
            const owned = await this.ownedTasks(query?.nMasterid, rows.map((row) => row?.nTaskid));
            if (!owned) return { ...FETCH_FAILED };
            tasks.push(...rows.filter((row) => owned.has(String(row?.nTaskid).toLowerCase())));
        }
        const seen = new Set<string>();
        return tasks.filter((row) => {
            const id = String(row?.nTaskid).toLowerCase();
            if (seen.has(id)) return false;
            seen.add(id);
            return true;
        });
    }


    @Get('viewtag')
    @CaseAccessAssignmentRoute('own rows of documents: the B1 own-work rule decides (teamCaseObjectIds / assertCanChangeCaseObjectsAsTeam)')
    async viewtag(@Query() query: ViewContactReq): Promise<any> {
        const docs = await this.readableDocs(query);
        if (docs === 'failed') return { ...FETCH_FAILED };
        if (!docs.kept.length) return [];
        return await this.assignService.viewTag({ ...query, jBDids: JSON.stringify(docs.kept) });
    }


    @Get('checkassignbundleexists')
    async checkCustomBundle(@Query() query: checkAssignBundleExistsReq): Promise<any> {
        return await this.assignService.checkCustomBundle(query);
    }



    @Get('file_metadata')
    async file_metadata(@Query() query: FileMetadataReq): Promise<any> {
        // Task 20: public.et_get_file_metadata answers each document's name, description, date of interest and exhibit
        // number by id alone, in any case. jBDids (a JSON array of document ids, as the SP's jsonb_array_elements_text
        // reads it) may name only documents of cases the token user (nMasterid, stamped by JwtMiddleware) may read: a
        // platform admin, or an active member whose access has not ended. An empty list names nothing: the SP as before.
        const ids = jsonIdList(query?.jBDids);
        if (!ids) throw new BadRequestException({ msg: -1, value: 'Document ids are required' });
        if (ids.length) {
            await assertCanReadCaseObjects(this.gate, this.db, query?.nMasterid, [{ kind: 'document', ids }], 'You are not permitted to read these documents');
        }
        return await this.assignService.file_metadata(query);
    }

    /**
     * Task 26 (C1, audit §3.2): the assign routes only ever read or write the caller's OWN rows of the documents they
     * name (BDContacts / BDTags; et_assign_task_list: tasks owned by or shared with the caller), for any document id, in
     * any case. Each document now needs a platform admin, an ACTIVE member of its case, or (the rows being the
     * caller's own) a caller assigned to a session of that case (DOCUMENT_SESSION_ASSIGNED_SQL); then the access limit
     * of those cases runs (its 403 / 503 pass). `nMasterid` is the token user JwtMiddleware wrote over the client's value.
     * Reads: the documents that fail are dropped; 'failed' for a malformed list or a failed look-up (the route's body).
     */
    private async readableDocs(query: { jBDids?: string; nMasterid?: string }): Promise<TeamCaseObjects | 'failed'> {
        const ids = jsonIdList(query?.jBDids);
        if (!ids) return 'failed';
        try {
            return await teamCaseObjectIds(this.gate, this.db, 'document', query?.nMasterid, ids, DOCUMENT_SESSION_ASSIGNED_SQL);
        } catch (error) {
            if (error instanceof InternalServerErrorException) return 'failed';
            throw error;
        }
    }

    /** Writes: all or nothing, before any SP: 403 DOCS_CHANGE_REFUSED unless every document passes (empty / malformed refused). */
    private async assertCanChangeDocs(nMasterid: unknown, ids: readonly unknown[]): Promise<void> {
        await assertCanChangeCaseObjectsAsTeam(this.gate, this.db, 'document', nMasterid, ids, DOCUMENT_SESSION_ASSIGNED_SQL, DOCS_CHANGE_REFUSED);
    }

    /** The tasks among `ids` the caller owns (TASKS_OWNED_SQL), lower case; null when the look-up failed. */
    private async ownedTasks(nMasterid: unknown, ids: readonly unknown[]): Promise<Set<string> | null> {
        const wanted = [...new Set(ids.filter((id): id is string => typeof id === 'string').map((id) => id.toLowerCase()))];
        if (!wanted.length) return new Set();
        try {
            const res: any = await this.db.rowQuery(TASKS_OWNED_SQL, [nMasterid, wanted]);
            if (!res?.success || !Array.isArray(res.data)) return null;
            return new Set(res.data.map((row: any) => String(row?.nTaskid).toLowerCase()));
        } catch {
            return null;
        }
    }



}
