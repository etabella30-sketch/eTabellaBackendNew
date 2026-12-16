import { BadRequestException, ForbiddenException, Injectable, InternalServerErrorException, Logger, ServiceUnavailableException } from '@nestjs/common';
import * as moment from 'moment-timezone';
import { ATTENTION_ACCESS, ATTENTION_LIST, ATTENTION_SUMMARY } from './attention-documents.query';
import { CaseLSReq, ConnectionsReq, dwdpathReq, ScanPaginationReq, UserLlogReq, UserLSReq } from '../../interfaces/caseactivity.interface';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCaseAccessLimit, CaseAccessGateService, lookupIsAdmin } from '@app/global/case-access';
import { ACT, actAllowedCases, assertActKey } from '@app/global/utility/module-permission/activity-keys';
import { ACTIVE_CASE_MEMBER_SQL, caseMemberParams, hasCaseMemberRow, isUuidText } from '@app/permissions';
import { DownloadexcelService } from './downloadexcel/downloadexcel.service';
import { parseCaseActivityDownload, resolveInsideAssets } from './caseactivity-download-path';
import { ConfigService } from '@nestjs/config';

/** GET caseactivity/download: its own reply bodies (never a path or an error text) and its log. */
const downloadLogger = new Logger('CaseactivityDownload');
const invalidFile = () => ({ msg: -1, value: 'Invalid file.' });
const caseRefused = () => ({ msg: -1, value: 'Case access required' });
const checkFailed = () => ({ msg: -1, value: 'Could not check access to this file.' });
const fileNotFound = () => ({ msg: -1, value: 'File not found.' });
const downloadFailed = () => ({ msg: -1, value: 'Could not download the file.' });
/** D5 (a), finding Y1: getuserlog shows a sign-in and activity log to its own person or to a super admin only. */
export const OWN_LOG_ONLY = 'You can view only your own activity log.';
const ownLogOnly = () => new ForbiddenException({ msg: -1, value: OWN_LOG_ONLY, message: OWN_LOG_ONLY, cCode: 'permission_denied' });

/**
 * Finding S1 (2026-12-16, owner: Option B, D1-D3 a): Case Home's figures (getBundledata, getBundlesizes,
 * getStoragedata) count only what the signed-in caller can open: the case's shared Master Bundle minus the folders and
 * files hidden from the caller (functions in migrations/dev_etabella_tech_uuid_2026-12-16_case_home_scoped_counts.sql).
 * nMasterid is the caller (the sign-in middleware stamps it over the query); without a caller or a case id: 403 before
 * any query. D2 (a): no View case activity check, the figures describe only what the caller can already open.
 */
function scopedCountsParams(body: { nCaseid?: unknown; nMasterid?: unknown }): { nCaseid: string; nMasterid: string } {
    const nCaseid = body?.nCaseid, nMasterid = body?.nMasterid;
    if (!isUuidText(nCaseid) || !isUuidText(nMasterid)) throw new ForbiddenException(caseRefused());
    return { nCaseid, nMasterid };
}

@Injectable()
export class CaseactivityService {
    private async attentionAccess(query: Record<string, string>): Promise<void> {
        const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
        if (!uuid.test(query.nCaseid || '') || !uuid.test(query.nMasterid || '')) throw new BadRequestException('Invalid case');
        const result = await this.db.rowQuery(ATTENTION_ACCESS, [query.nCaseid, query.nMasterid]);
        if (!result.success) throw new InternalServerErrorException('Unable to load updates');
        if (!result.data?.[0]?.allowed) throw new ForbiddenException('Case access required');
        // Task 26 (class A, audit §4): then the access limit of the case (an ended member: 403 case_access_ended while
        // CASE_ACCESS_ENFORCE is on; a failed check 503), as the interceptor does for nCaseid; ATTENTION_ACCESS unchanged.
        await assertCaseAccessLimit(this.gate, this.db, query.nMasterid, [{ nCaseid: query.nCaseid }]);
        // Activity card D1 (a): then View case activity in the case (403 with its sentence, 503 when it cannot be read).
        await assertActKey(this.db, query.nMasterid, query.nCaseid, ACT.VIEW);
    }

    /** Activity card D7 (a): the old Case Activity Log routes ask View case activity in the case they name. */
    private viewActivity(body: { nCaseid?: string; nMasterid?: string }): Promise<void> {
        return assertActKey(this.db, body.nMasterid, body.nCaseid, ACT.VIEW);
    }

    async attentionSummary(query: Record<string, string>): Promise<any> {
        await this.attentionAccess(query);
        if (!moment.tz.zone(query.timeZone || '') || !/^\d{4}-\d{2}-\d{2}$/.test(query.day || '')) throw new BadRequestException('Invalid date or timezone');
        const today = moment.tz(query.day, 'YYYY-MM-DD', true, query.timeZone);
        if (!today.isValid()) throw new BadRequestException('Invalid date');
        const addedFrom = today.toISOString();
        const addedTo = today.clone().add(1, 'day').toISOString();
        const updatedFrom = today.clone().subtract(1, 'day').toISOString();
        const asOf = new Date().toISOString();
        const result = await this.db.rowQuery(ATTENTION_SUMMARY,
            [query.nCaseid, query.nMasterid, updatedFrom, addedFrom, asOf, addedTo]);
        if (!result.success || !result.data?.[0]) throw new InternalServerErrorException('Unable to load document updates');
        return { ...result.data[0], addedFrom, addedTo, updatedFrom, updatedTo: addedFrom, asOf };
    }

    async attentionDocuments(query: Record<string, string>): Promise<any> {
        await this.attentionAccess(query);
        const from = Date.parse(query.from), to = Date.parse(query.to), asOf = Date.parse(query.asOf);
        const page = Number(query.page || 1);
        const qualified = (s: string) => /^\d{4}-\d{2}-\d{2}T.*(?:Z|[+-]\d{2}:\d{2})$/.test(s || '');
        if (!['added', 'updated'].includes(query.kind) || ![query.from, query.to, query.asOf].every(qualified)
            || ![from, to, asOf].every(Number.isFinite) || to <= from || to - from > 32 * 86400000
            || asOf > Date.now() + 60000 || !Number.isInteger(page) || page < 1 || page > 100000) {
            throw new BadRequestException('Invalid activity filter');
        }
        const result = await this.db.rowQuery(ATTENTION_LIST,
            [query.nCaseid, query.nMasterid, query.from, query.to, query.asOf, query.kind, (page - 1) * 50]);
        if (!result.success || !result.data?.[0]) throw new InternalServerErrorException('Unable to load documents');
        return { ...result.data[0], page, pageSize: 50 };
    }

    filepath: string = this.config.get<string>('ASSETS');
    constructor(private db: DbService, private dwexcel: DownloadexcelService, private config: ConfigService, private gate: CaseAccessGateService) { }



    async getCasels(body: CaseLSReq): Promise<any> {
        let res = await this.db.executeRef('activity_casels', body);
        if (res.success) {
            // Activity card D7 (a): only the cases where View case activity is on (none listed when it cannot be read).
            const rows: any[] = Array.isArray(res.data?.[0]) ? res.data[0] : [];
            const allowed = await actAllowedCases(this.db, body.nMasterid, rows.map((r) => r?.nCaseid), ACT.VIEW);
            if (allowed === 'down') throw new ServiceUnavailableException({ msg: -1, value: 'Try again', message: 'Your permissions could not be checked. Try again.' });
            return rows.filter((r) => allowed.has(r?.nCaseid));
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getUserls(body: UserLSReq): Promise<any> {
        await this.viewActivity(body);
        let res = await this.db.executeRef('activity_userls', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    /**
     * D5 (a), finding Y1: et_activity_userlog returns any person's sign-in and activity log, so the caller (nMasterid,
     * set by the sign-in middleware) must be that person or a super admin (`isAdmin` from the sign-in, else read from
     * UserMaster); anyone else gets 403 before the function runs. Then View case activity in the named case (D7).
     */
    async getUserLog(body: UserLlogReq, isAdmin?: boolean): Promise<any> {
        const self = typeof body.nUserid === 'string' && typeof body.nMasterid === 'string'
            && body.nUserid.toLowerCase() === body.nMasterid.toLowerCase();
        if (!self) {
            const admin = isAdmin ?? (typeof body.nMasterid === 'string' && await lookupIsAdmin(this.db, body.nMasterid));
            if (admin !== true) throw ownLogOnly();
        }
        await this.viewActivity(body);
        let res = await this.db.executeRef('activity_userLog', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getSessionls(body: UserLSReq): Promise<any> {
        await this.viewActivity(body);
        let res = await this.db.executeRef('activity_session', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getConnections(body: ConnectionsReq): Promise<any> {
        await this.viewActivity(body);
        body['ref'] = 2;
        let res = await this.db.executeRef('activity_connections', body);
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    /**
     * Case Home's Total documents / PDF / other / folders (finding S1, scopedCountsParams): `et_activity_bundledata_scoped`,
     * cursor 1 the count per file type, cursor 2 one row `nBids` (D1 a: the shared Master Bundle folders the caller
     * can see), `nBDids`, `nBytes`.
     */
    async getBundledata(body: UserLSReq): Promise<any> {
        let res = await this.db.executeRef('activity_bundledata_scoped', { ...scopedCountsParams(body), ref: 2 });
        if (res.success) {
            return res.data;
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getScandata(body: UserLSReq): Promise<any> {
        await this.viewActivity(body);
        let res = await this.db.executeRef('activity_scandata', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    async getScan_paginate(body: ScanPaginationReq): Promise<any> {
        await this.viewActivity(body);
        let res = await this.db.executeRef('activity_paginate_scan', body);
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }


    async downlaodscan_paginate(body: ScanPaginationReq): Promise<any> {
        await this.viewActivity(body);
        let res = await this.db.executeRef('activity_paginate_scandata', body);
        if (res.success) {
            const cPath = await this.generateExcel(body.nCaseid, res.data[0]);
            return { msg: 1, value: 'Success', cPath: cPath }
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    generateExcel(nCaseid, data) {
        return this.dwexcel.generateExcel(nCaseid, data)
    }

    /**
     * `et_case_bundle_sizes_scoped` (finding S1, scopedCountsParams) — one row per top-level shared Master Bundle folder
     * the caller can see (`nBundleid`, `cBundletag`, `cBundlename`, `nDocs`, `nBytes`, counted through its visible
     * sub-folders) plus a trailing `nBundleid = null` row for visible documents filed outside any folder. Same
     * population as getBundledata.
     */
    async getBundleSizes(body: UserLSReq): Promise<any> {
        let res = await this.db.executeRef('case_bundle_sizes_scoped', scopedCountsParams(body));
        if (res.success) {
            return res.data[0];
        } else {
            return { msg: -1, value: 'Failed to fetch', error: res.error }
        }
    }

    /**
     * Case Home's Total bundle size (finding S1, D3 a): the recorded file sizes of the documents the caller can open
     * (`nBytes` of et_activity_bundledata_scoped), the same total as the getBundlesizes rows. It replaced an S3 listing
     * of the whole case prefix (every team's uploads), which could not be scoped to a person. `{msg:-1}` when unknown.
     */
    async getStorageSize(body: UserLSReq): Promise<{ msg: number; totalSize?: number }> {
        const res = await this.db.executeRef('activity_bundledata_scoped', { ...scopedCountsParams(body), ref: 2 });
        const raw = res.success ? res.data?.[1]?.[0]?.nBytes : undefined;
        const bytes = raw === undefined || raw === null || raw === '' ? NaN : Number(raw);
        return Number.isFinite(bytes) && bytes >= 0 ? { msg: 1, totalSize: bytes } : { msg: -1 };
    }

    /**
     * GET caseactivity/download serves only the case export downlaodscan_paginate wrote (parseCaseActivityDownload),
     * to the verified caller (`nUserid` from the stamped etCaller, `isAdmin` from the sign-in middleware; never the
     * query's nMasterid). The producer has no case check of its own, so the rule is: a platform admin, or a member of
     * the export's case (ACTIVE_CASE_MEMBER_SQL: an active row of an active account, G2); then the per-case access limit; then the file must resolve inside ASSETS.
     * Nothing touches the file system before the path is accepted; a failed look-up refuses.
     */
    async downloadFile(query: dwdpathReq, res: any, nUserid: unknown, isAdmin?: boolean): Promise<void> {
        const file = parseCaseActivityDownload(query?.cPath);
        if (!file) throw new BadRequestException(invalidFile());
        if (!isUuidText(nUserid)) throw new ForbiddenException(caseRefused());

        if (isAdmin !== true) {
            const params = caseMemberParams(file.nCaseid, nUserid);
            if (!params) throw new ForbiddenException(caseRefused());
            let found: any;
            try {
                found = await this.db.rowQuery(ACTIVE_CASE_MEMBER_SQL, [params[0], params[1]]);
            } catch {
                found = null;
            }
            if (!found?.success) {
                downloadLogger.error(`membership look-up failed: case=${file.nCaseid}`);
                throw new InternalServerErrorException(checkFailed());
            }
            if (!hasCaseMemberRow(found.data)) throw new ForbiddenException(caseRefused());
        }

        await assertCaseAccessLimit(this.gate, this.db, nUserid, [{ nCaseid: file.nCaseid }], undefined, isAdmin);

        if (typeof this.filepath !== 'string' || this.filepath === '') {
            downloadLogger.error('ASSETS is not configured');
            throw new InternalServerErrorException(downloadFailed());
        }
        const full = resolveInsideAssets(this.filepath, file.relPath);
        if (!full) throw new BadRequestException(invalidFile());

        res.download(full, file.fileName, (err: any) => {
            if (!err) return;
            const code = typeof err.code === 'string' && /^[A-Z0-9_]{1,32}$/.test(err.code) ? err.code : 'error';
            downloadLogger.warn(`download failed: case=${file.nCaseid} file=${file.fileName} code=${code}`);
            if (res.headersSent) return;
            const missing = err.code === 'ENOENT' || err.status === 404 || err.statusCode === 404;
            res.status(missing ? 404 : 500).send(missing ? fileNotFound() : downloadFailed());
        });
    }
}
