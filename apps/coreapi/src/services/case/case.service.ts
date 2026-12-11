import { DbService } from '@app/global/db/pg/db.service';
import { Injectable } from '@nestjs/common';
import { CaseCreationResonce, CaseDeleteReq, CaseDeleteRes, CaseDetailReq, CaseDetailResponce, CaseModal, NotificationDelete, NotificationReq } from '../../interfaces/case.interface';
import { FilesystemService } from '@app/global/utility/filesystem/filesystem.service';
import { withHearingWallClock } from './hearing-wall-clock';
import { isRolesBusy, rolesBusy } from '../permission/roles-busy';

@Injectable()
export class CaseService {

    constructor(private db: DbService, public fs: FilesystemService) {

    }


    async casebuilder(body: CaseModal): Promise<CaseCreationResonce> {
        let res = await this.db.executeRef('admin_insertupdate_case', body);
        if (res.success) {
            const nCaseid = res.data[0][0]["nCaseid"];
            // Only a case that was created gets its folder and Unassigned issue: a refusal row ('Admin rights required',
            // or migration D's 'Roles are being updated, try again') has no nCaseid and is passed on as it came.
            if (body.permission == 'N' && nCaseid) {
                await this.fs.createDirectoryHierarchy('doc/case' + nCaseid);
                // Seed the default Unassigned issue (cColor='FFFF00') under
                // the case's Unassigned claim so QFact captures with no
                // explicit issue selection have a real issue to attach to.
                // SP is idempotent; failure must not block case creation —
                // log and continue. See 2026-04-30_unassigned_issue_seed.sql.
                // nUserid intentionally not passed — system-seeded rows
                // (the existing 65 Unassigned issues, the original
                // sessionbuilder seed) all have nUserid NULL; we match.
                try {
                    await this.db.executeRef('realtime_ensure_unassigned_issue', { nCaseid });
                } catch (err) {
                    console.error('ensure_unassigned_issue failed for case', nCaseid, err);
                }
            }
            return res.data[0][0];
        } else if (isRolesBusy(res.error)) {
            // Migration D: the new case's seed found the global roles key busy (55P03); nothing was written.
            return rolesBusy();
        } else {
            return { msg: -1, value: 'Creation failed', error: res.error }
        }
    }

    /**
     * Case card plan C1 (b), 2026-12-11: true when View case is on for the person in the case, read from the catalogue
     * (et_my_case_catalogue, migration 2026-12-11a: an active team row, and no UserPermission row for module 16). Ended
     * access and archived cases are the case-access check's business. False on any doubt (bad ids, a database error).
     */
    async viewCaseOn(nCaseid: unknown, nUserid: unknown): Promise<boolean> {
        if (typeof nCaseid !== 'string' || !nCaseid || typeof nUserid !== 'string' || !nUserid) return false;
        const res: any = await this.db.rowQuery(
            'SELECT EXISTS (SELECT 1 FROM public.et_my_case_catalogue($1::uuid, $2::uuid) c WHERE c."cKey" = $3) AS ok',
            [nCaseid, nUserid, 'case.view_case']);
        return !!(res?.success && res?.data?.[0]?.ok === true);
    }

    async getCaseDetail(body: CaseDetailReq): Promise<CaseDetailResponce> {
        let res = await this.db.executeRef('admin_case_getdetail', body);
        if (res.success) {
            return withHearingWallClock(res.data[0][0]);
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getCaseinfo(body: CaseDetailReq): Promise<CaseDetailResponce> {
        let res = await this.db.executeRef('admin_case_getinfo', body);
        if (res.success) {
            return withHearingWallClock(res.data[0][0]);
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async deleteCase(body: CaseDeleteReq): Promise<CaseDeleteRes> {
        let res = await this.db.executeRef('admin_case_delete', body);
        if (res.success) {
            // call another service for 
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getNotification(body: NotificationReq): Promise<any> {
        let res = await this.db.executeRef('notification_list', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async syncNotification(body: NotificationReq): Promise<any> {
        let res = await this.db.executeRef('notification_sync', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async clearAllNotitfiactions(body: NotificationDelete): Promise<any> {
        let res = await this.db.executeRef('notification_delete', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

}
