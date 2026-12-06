import { DbService } from '@app/global/db/pg/db.service';
import { effectiveZone, readCaseZones } from '../team/team-setup/access-limit-zone';
import { ForbiddenException, Injectable, HttpException, HttpStatus } from '@nestjs/common';
import { AdminUserListReq, CaseCountReq, CaseCountResponce, CaseListReq, CaseListResponce, RtSimSourceReq, RtSimSourceRes, RtSimSourceSetReq, archiveCaseReq, archiveCaseRes } from '../../interfaces/admin-dashboard.interface';

@Injectable()
export class AdminDashboardService {

    constructor(private db: DbService) {

    }


    async getCaseList(body: CaseListReq): Promise<CaseListResponce> {
        body.ref = 3;
        let res = await this.db.executeRef('admindashboard', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }



    async getCaseListCount(body: CaseCountReq): Promise<CaseCountResponce> {
        let res = await this.db.executeRef('admindashboard_count', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async getarchiveCase(body: CaseListReq): Promise<CaseListResponce> {
        body.ref = 3;
        let res = await this.db.executeRef('admin_archivecase', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async archiveCase(body: archiveCaseReq): Promise<archiveCaseRes> {
        let res = await this.db.executeRef('archivecase', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    /**
     * The one case whose documents RT Simulation (RT demo) links open from.
     * The SP re-checks UserMaster.isAdmin: the middleware's admin flag is a
     * sign-in-time copy, so a demoted admin is refused here straight away.
     */
    async getRtSimSource(query: RtSimSourceReq): Promise<RtSimSourceRes> {
        const res = await this.db.executeRef('rt_sim_source_get', { nMasterid: query.nMasterid });
        if (!res.success) return { msg: -1, value: 'Failed to fetch', error: res.error };
        return this.refuseNonAdmin(res.data?.[0]?.[0]) ?? { msg: 1, nCaseid: null };
    }

    /** Turn a case on (it replaces any other source) or off (clears it only while it is still this case). */
    async setRtSimSource(body: RtSimSourceSetReq): Promise<RtSimSourceRes> {
        const res = await this.db.executeRef('rt_sim_source_set', {
            nCaseid: body.nCaseid,
            bEnabled: body.bEnabled,
            nMasterid: body.nMasterid,
        });
        if (!res.success) return { msg: -1, value: 'Failed to save', error: res.error };
        return this.refuseNonAdmin(res.data?.[0]?.[0]) ?? { msg: -1, value: 'Failed to save' };
    }

    /** Everyone with their cases and access ends (the SP re-checks that the caller is a super admin). */
    async getUsers(query: AdminUserListReq): Promise<any> {
        const res = await this.db.executeRef('admin_userlist', query);
        const page = res.success ? res.data?.[0]?.[0] : undefined;
        if (!page) return { msg: -1, value: 'Could not read the people list' };
        return this.withCaseZones(page);
    }

    /**
     * Task 27 R4: every case of every person gets cTimezone, the zone its access limit day is read in (the case zone,
     * else the server default). One query for all the cases on the page; a failed read leaves the page unchanged.
     */
    private async withCaseZones(page: any): Promise<any> {
        const rows: any[] = Array.isArray(page?.jRows) ? page.jRows : [];
        const ids = [...new Set(rows.flatMap((u) => (Array.isArray(u?.jCases) ? u.jCases : []).map((c: any) => c?.nCaseid))
            .filter((id: unknown): id is string => typeof id === 'string'))];
        if (!ids.length) return page;
        const zones = await readCaseZones(this.db, ids);
        if (!zones) return page;
        return {
            ...page,
            jRows: rows.map((u) => (Array.isArray(u?.jCases)
                ? { ...u, jCases: u.jCases.map((c: any) => ({ ...c, cTimezone: effectiveZone(zones.get(String(c?.nCaseid).toLowerCase())) })) }
                : u)),
        };
    }

    private refuseNonAdmin(row: RtSimSourceRes | undefined): RtSimSourceRes | undefined {
        if (row && Number(row.msg) === -1 && row.value === 'Admin rights required') {
            throw new ForbiddenException('Admin rights required');
        }
        return row;
    }

}
