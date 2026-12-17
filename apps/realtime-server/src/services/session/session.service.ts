import { DbService } from '@app/global/db/pg/db.service';
import { Inject, Injectable, OnApplicationBootstrap, Optional, Logger } from '@nestjs/common';
import { dbFailureReply } from '@app/global/utility/db-failure-reply';
import { ActiveSessionDetailReq, ActiveSessionReq, CaseListReq, DocInfoReq, DocInfoRes, DocinfoReq, RTLogsReq, RTLogsSessionUserReq, RTLogsUserLGReq, SearchedUserListReq, ServerBuilderReq, SessionBuilderReq, SessionByCaseIdReq, SessionsByCaseIdsReq, SessionDataReq, SessionDataV2Req, SessionDeleteReq, SessionListReq, TranscriptFileReq, assignMentReq, bundleDetailSEC, caseDetailSEC, createUserInterfaceReq, filedataReq, filedataRes, logJoinReq, publishSEC, sectionDetailSEC, sessionDertailReq, setServerReq, synsSessionsMDL, updateTransStatusMDL, userListReq, userSesionData } from '../../interfaces/session.interface';
import { DateTimeService } from '@app/global/utility/date-time/date-time.service';
import { SchedulerService } from '@app/global/utility/scheduler/scheduler.service';
import { FirebaseService } from '../firebase/firebase.service';
import { Server } from 'socket.io';
import { UsersService } from '../users/users.service';
import { promises as fsPromises } from 'fs';
import * as path from 'path';
import * as fs from 'fs';
import { promises as fss } from 'fs';
import { promisify } from 'util';
import { ConfigService } from '@nestjs/config';
import { IssueService } from '../issue/issue.service';
import { AnnotTransferService } from '../annot-transfer/annot-transfer.service';
import { query } from 'express';
import * as ExcelJS from 'exceljs';
import { FeedDataService } from '../feed-data/feed-data.service';
import { ConversionJsService } from '../conversion.js/conversion.js.service';
import { EclipseSessionService } from '../eclipse-session/eclipse-session.service';
import { schemaType } from '@app/global/interfaces/db.interface';
import * as moment from 'moment-timezone';
import { isSafeBasename, isUuid } from '../utility/safe-path';
import { CASE_OF_BUNDLE_DETAIL_SQL, CASE_OF_BUNDLE_SQL, CASE_OF_SECTION_SQL, callerCanListCaseSessions, callerCanSeeSession, callerIsOnCase, caseOf, casesCallerCanList, casesCallerMayList, scopeCaseSessionRows, scopeCasesSessionRows, sessionIsLive, sessionsCallerMayList } from './session-access-gate';
import type { RealtimeUser } from '../../middleware/realtime-auth.middleware';
import { CompletenessVerdict, TranscriptCompletenessService, acknowledgementRequested, completenessSummary, toBlockedResponse } from '../transcript-completeness/transcript-completeness.service';
import { EDGE_ASSIGN_PUSH, EdgeAssignPush } from '../transcript-completeness/edge-assign-push';
import { KafkaGlobalService } from '@app/global/utility/kafka/kafka.shared.service';
import { announceCaseAccessChanged } from '@app/global/case-access';

/**
 * The venue-edge columns of listed sessions (2026-10-01 rt_edge migration, file 02), for rows that ever had a feed
 * path ('D'/'E'/'H') or are a later part of a split hearing. Plain SQL like SESSION_ACCESS_SQL.
 */
export const SESSION_VENUE_FIELDS_SQL = `SELECT "nSesid", "cFeedSource", "nEdgeid", "nPartNo", "nPrevPartSesid", "cSyncState"
  FROM "RSessionMaster"
 WHERE "nSesid" = ANY($1::uuid[]) AND ("cFeedSource" IS NOT NULL OR "nPrevPartSesid" IS NOT NULL OR "bEverEdge")`;

@Injectable()
export class SessionService implements OnApplicationBootstrap {
    /** Failed database calls are logged here, never sent back (Realtime card R2). */
    private readonly failureLog = new Logger(SessionService.name);

    public tempFilePath = './assets/export-excel';
    private readFileAsync = promisify(fs.readFile);

    private realtimeSchema: schemaType = 'realtime';
    /** D16 gate, over this service's own DbService (no new DI dependency). */
    private completenessGate?: TranscriptCompletenessService;
    constructor(private db: DbService, public dateTimeService: DateTimeService, private annotTransfer: AnnotTransferService, @Inject('WEB_SOCKET_SERVER') private ios: Server, public schedulerService: SchedulerService, private firebaseService: FirebaseService, private user: UsersService,
        private readonly config: ConfigService, private issueService: IssueService, private feedData: FeedDataService,
        private conversionJs: ConversionJsService, private eclipseSession: EclipseSessionService,
        // Pushes c.assign{op:'end'} to a venue box (spec 4.4); provided by the edge module, absent until then.
        @Optional() @Inject(EDGE_ASSIGN_PUSH) private readonly edgeAssignPush?: EdgeAssignPush,
        // CASE-ACCESS-CHANGED after session/assign (Task 24). Absent without Kafka: nothing is sent.
        @Optional() private readonly kafka?: KafkaGlobalService) {

    }

    private get completeness(): TranscriptCompletenessService {
        if (!this.completenessGate) this.completenessGate = new TranscriptCompletenessService(this.db);
        return this.completenessGate;
    }

    async onApplicationBootstrap() {
        // console.log('Session initing')
        let res = await this.db.executeRef('realtime_upcomming_sessions', {});
        if (res.success) {
            // for (let x of res.data[0]) {
            //     this.setSchedular(x)
            // }
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_upcomming_sessions', 'Failed to fetch', res)
        }
    }

    /**
     * Task 20: GET session/list, session/todaysessions and session/caselist. Their SPs (et_realtime_sessionlist,
     * et_realtime_todays_sessions, et_realtime_caselist) list the sessions (or the cases) of a realtime operator code
     * (cUnicuserid) in every case, whoever asks, and name no case before they run. So the SP runs with its arguments
     * unchanged and its rows are then cut to what the token user (req.user from RealtimeAuthMiddleware, never a query
     * id) may see, by the rules this app already applies, with an ACTIVE team row required (fix round 1, review I2,
     * owner 2026-12-05 "Yes, refuse inactive"):
     *  - session rows: sessionsCallerMayList (@app/permissions SESSIONS_LIST_ACCESS_SQL: the socket / session-read rule
     *    with TeamRelation cStatus 'A'): assigned to the session or an active member of its case, access to the case
     *    not ended, session not deleted;
     *  - case rows: casesCallerMayList (CASES_LIST_AUDIENCE_SQL: session/getSessionsByCaseIds' rule, same change).
     * A global admin keeps every row with no look-up. No user, a failed look-up or a row without a usable id keeps
     * nothing (fails closed, as getSessionsByCaseIdsAsCaller). The SP's own failure answer and an empty page are
     * returned as before. Rows keep the SP's order; a page may come back shorter than the SP's page size.
     */
    async getSessionsAsCaller(body: SessionListReq, user: RealtimeUser | undefined): Promise<any> {
        return this.keepRowsCallerMaySee(await this.getSessions(body), user, 'nSesid', sessionsCallerMayList);
    }

    /** GET session/todaysessions: see getSessionsAsCaller. */
    async getTodaySessionsAsCaller(body: any, user: RealtimeUser | undefined): Promise<any> {
        return this.keepRowsCallerMaySee(await this.getTodaySessions(body), user, 'nSesid', sessionsCallerMayList);
    }

    /** GET session/caselist: see getSessionsAsCaller. */
    async getCaseListAsCaller(body: CaseListReq, user: RealtimeUser | undefined): Promise<any> {
        return this.keepRowsCallerMaySee(await this.getCaseList(body), user, 'nCaseid', casesCallerMayList);
    }

    private async keepRowsCallerMaySee(
        rows: any,
        user: RealtimeUser | undefined,
        key: 'nSesid' | 'nCaseid',
        allowedOf: (db: DbService, user: RealtimeUser | undefined, ids: unknown[]) => Promise<Set<string>>,
    ): Promise<any> {
        if (!Array.isArray(rows) || !rows.length) return rows;
        if (user?.isAdmin === true && isUuid(user.userId)) return rows;
        const allowed = await allowedOf(this.db, user, rows.map((row) => row?.[key]));
        return rows.filter((row) => isUuid(row?.[key]) && allowed.has(row[key].toLowerCase()));
    }

    async getSessions(body: SessionListReq): Promise<any> {
        // body.dDate = this.dateTimeService.getCurrentTime();
        let res = await this.db.executeRef('realtime_sessionlist', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_sessionlist', 'Failed to fetch', res)
        }
    }

    async getSessiondata(body: SessionDataReq): Promise<any> {
        let res = await this.db.executeRef('realtime_sessiondata', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_sessiondata', 'Failed to fetch', res)
        }
    }

    async getSessiondataV2(body: SessionDataV2Req): Promise<any> {
        debugger;
        let res = await this.db.executeRef('realtime_sessiondata', body);
        if (res.success) {

            try {
                if (res.data[0].length) {
                    // Pass the SP-computed isTrans (cStatus='P' OR (isTranscript AND
                    // isUploaded)) instead of raw cStatus. Otherwise sessions
                    // upload-published before the et_transcript_publish SP fix
                    // landed (cStatus stuck at 'C' but isTranscript+isUploaded=true)
                    // would fall back to the draft page-count and the toolbar
                    // would read "Page 1 of {draft}" instead of "{published}".
                    const obj = await this.getFilesCount(body.nSesid, res.data[0][0]?.isTrans)
                    res.data[0][0] = { ...res.data[0][0], maxNumber: obj.maxNumber, pageRes: obj.pageRes }
                }
            } catch (error) {
            }

            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_sessiondata', 'Failed to fetch', res)
        }
    }




    async getFilesCount(nSesid, isTrans?: boolean): Promise<any> {
        try {
            if (!nSesid) {
                return { pageRes: null, maxNumber: 0 };
            }

            // Published sessions: read from the published transcript JSON file
            // (REALTIME_PATH/s_{nSesid}.json) which has the post-pagination page
            // array. Without this, maxNumber reflects the DRAFT page count even
            // when the user views the published transcript — e.g., toolbar shows
            // "Page 1 of 200" when the published version has 254 pages.
            //
            // Uses isTrans (the SP-computed OR expression
            //   cStatus='P' OR (isTranscript=true AND isUploaded=true))
            // instead of a narrow cStatus='P' check. Two reasons:
            //   1. Upload-published sessions historically had cStatus='C' (the
            //      old et_realtime_transcript_upload_status forgot to set it,
            //      patched in the 2026-05-09 migration).
            //   2. RT-publish via the admin "Published" button on stale dev DBs
            //      could leave cStatus='C' (the old et_transcript_publish SP
            //      forgot the cStatus update; patched in deploy_publish_annot_fix.sql).
            // Both are now fixed at the SP layer + backed up by the cStatus
            // backfill in scripts/backfill_nTLine.sql, but using isTrans here
            // keeps this function correct even if a fresh prod deploy lands
            // out-of-order.
            if (isTrans === true) {
                try {
                    const transcriptPath = path.join(
                        this.config.get<string>('REALTIME_PATH') || '',
                        `s_${nSesid}.json`
                    );
                    const raw = await fsPromises.readFile(transcriptPath, 'utf8');
                    const pages = JSON.parse(raw);
                    if (Array.isArray(pages) && pages.length > 0) {
                        const maxNumber = pages.length;
                        const lastPage = pages[maxNumber - 1];
                        console.log(`Published transcript page count: ${maxNumber} for session ${nSesid}`);
                        return { maxNumber, pageRes: lastPage };
                    }
                } catch (err) {
                    console.warn(`Published transcript not found for ${nSesid}, falling back to draft folder`);
                }
            }

            // Draft / fallback: count page_N.json files in data/dt_{nSesid}/
            const folderPath = `data/dt_${nSesid}`;
            const files = await fsPromises.readdir(folderPath);
            const maxNumber = files.reduce((max, file) => {
                const num = parseInt(file.replace(/\D+/g, ''), 10);
                return num > max ? num : max;
            }, 0);
            // Folder made but no page written yet: pages are 1-based, so there
            // is no page_0.json to read.
            if (maxNumber < 1) return { pageRes: null, maxNumber: 0 };

            const filePath = path.join(folderPath, `page_${maxNumber}.json`);

            const pageRes = await this.processFile(filePath);

            console.log(`The maximum folder number is: ${maxNumber}`);
            return { maxNumber, pageRes };
        } catch (error) {
            // A live session that has not received its first line has no page
            // folder yet — a normal state (page count 0), not an error.
            if (error?.code !== 'ENOENT') console.error(`Error reading directory: ${error.message}`);
        }
        return { pageRes: null, maxNumber: 0 };
    }


    private async processFile(filePath: string): Promise<string> {
        const data = await fsPromises.readFile(filePath, { encoding: 'utf8' });
        return data;
    }



    /**
     * GET session/getSessionsByCaseId. With no nCaseid the SP lists every case's sessions, so nCaseid
     * is required; the caller must be a global admin, on the case's team, or assigned to one of its
     * sessions (see CASE_SESSIONS_AUDIENCE_SQL). Anyone else gets the SP's empty list, not a 403: the
     * legacy RT toolbar also runs on /individual/doc, where its interceptor turns a 403 into a
     * redirect to the dashboard, and both frontends read [] as "no sessions".
     */
    async getSessionByCaseIdAsCaller(body: SessionByCaseIdReq, user: RealtimeUser | undefined): Promise<any> {
        if (!(await callerCanListCaseSessions(this.db, user, body?.nCaseid))) return [];
        // Task 30 fix round 2 (N1): a caller with no active team row (inactive = removed) sees only their assigned sessions.
        return scopeCaseSessionRows(this.db, user, body?.nCaseid, await this.getSessionByCaseId(body));
    }

    /**
     * POST session/getSessionsByCaseIds: getSessionByCaseIdAsCaller for many cases in one request and one SQL
     * (et_realtime_combo_sessionlist_bycases), for the RT Production lane that used to ask once per case. Rows
     * carry "nCaseid"; cases the caller may not list are dropped (casesCallerCanList, the same rule), and the
     * venue fields are added once for the whole list.
     */
    async getSessionsByCaseIdsAsCaller(body: SessionsByCaseIdsReq, user: RealtimeUser | undefined): Promise<any> {
        const allowed = await casesCallerCanList(this.db, user, Array.isArray(body?.nCaseids) ? body.nCaseids : []);
        if (!allowed.size) return [];
        const cType = typeof body?.cType === 'string' && body.cType.trim() ? body.cType.trim() : undefined;
        const res = await this.db.executeRef('realtime_combo_sessionlist_bycases', { nCaseids: [...allowed], ...(cType ? { cType } : {}) });
        if (res.success) {
            // Task 31 (N1, ruling from Task 30 fix round 2 concern 6): a case where the caller has no active team row
            // lists only the sessions they are assigned to; members and platform admins are unchanged.
            return await this.withVenueFields(await scopeCasesSessionRows(this.db, user, res.data[0]));
        }
        return dbFailureReply(this.failureLog, 'realtime_combo_sessionlist_bycases', 'Failed to fetch realtime_combo_sessionlist_bycases', res);
    }

    async getSessionByCaseId(body: SessionByCaseIdReq): Promise<any> {
        let res = await this.db.executeRef('realtime_combo_sessionlist', body);
        if (res.success) {
            return await this.withVenueFields(res.data[0]);
        } else {
            return dbFailureReply(this.failureLog, 'realtime_combo_sessionlist', 'Failed to fetch realtime_combo_sessionlist', res)
        }
    }

    /**
     * Spec §9 (RT Production lane): the venue-edge columns of the listed sessions (cFeedSource, nEdgeid, nPartNo,
     * nPrevPartSesid, cSyncState), which et_realtime_combo_sessionlist does not select. Only while the venue edge is
     * on (EDGE_ENABLED): one read for the whole list, and only the non-null values of rows that ever had a feed path
     * or a split are added, so a direct-cloud session's row is exactly today's. Off, or if the read fails (the
     * migration is not applied), the list is returned untouched.
     */
    private async withVenueFields(rows: any): Promise<any> {
        if (!Array.isArray(rows) || !rows.length || !this.edgeOn()) return rows;
        const ids = [...new Set(rows.map((r) => String(r?.nSesid ?? '').toLowerCase()).filter((id) => isUuid(id)))];
        if (!ids.length) return rows;
        let found: any[] = [];
        try {
            const res = await this.db.rowQuery(SESSION_VENUE_FIELDS_SQL, [ids]);
            if (!res?.success || !Array.isArray(res.data)) return rows;
            found = res.data;
        } catch {
            return rows;
        }
        const byId = new Map(found.map((r) => [String(r?.nSesid ?? '').toLowerCase(), r]));
        return rows.map((row) => {
            const venue = byId.get(String(row?.nSesid ?? '').toLowerCase());
            if (!venue) return row;
            const extra: Record<string, any> = {};
            for (const key of ['cFeedSource', 'nEdgeid', 'nPartNo', 'nPrevPartSesid', 'cSyncState']) {
                if (venue[key] !== null && venue[key] !== undefined && !(key in row)) extra[key] = venue[key];
            }
            return Object.keys(extra).length ? { ...row, ...extra } : row;
        });
    }

    private edgeOn(): boolean {
        const raw = String(typeof this.config?.get === 'function' ? this.config.get('EDGE_ENABLED') ?? '' : '').trim().toLowerCase();
        return raw === '1' || raw === 'true';
    }


    async getlivesessionbycaseid(body: SessionByCaseIdReq): Promise<any> {
        let res = await this.db.executeRef('realtime_livesession_bycaseid', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_livesession_bycaseid', 'Failed to fetch realtime_combo_sessionlist', res)
        }
    }





    async getAssignedusers(body: sessionDertailReq): Promise<any> {
        let res = await this.db.executeRef('realtime_assignedusers', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_assignedusers', 'Failed to fetch', res)
        }
    }

    async sessionBuilder(body: SessionBuilderReq): Promise<any> {
        let res = await this.db.executeRef('realtime_insertupdate_session', body);
        if (res.success) {



            try {
                if (res.data[0][0]["dDate"]) {
                    // The SP row has no cTimezone column in its cursor — carry
                    // the request's hearing zone so the start fires at
                    // hearing-local time, not server-local.
                    this.sessionSchedular({ ...res.data[0][0], cTimezone: body.cTimezone });
                }

            } catch (error) {
            }
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_insertupdate_session', 'Failed to fetch', res)
        }
    }

    /**
     * SchedulerService parses its date strings with plain moment() — the
     * SERVER's zone. Session dates are hearing-local wall clock, so re-render
     * them as the server-local instant first. No zone (or an unknown one)
     * leaves the string untouched, which is the legacy behavior.
     */
    private toServerLocal(dateTimeStr: string, cTimezone?: string): string {
        if (!dateTimeStr || !cTimezone || !moment.tz.zone(cTimezone)) return dateTimeStr;
        const parsed = moment.tz(String(dateTimeStr).replace('T', ' '), 'YYYY-MM-DD HH:mm:ss', cTimezone);
        if (!parsed.isValid()) return dateTimeStr;
        return parsed.local().format('YYYY-MM-DD HH:mm:ss');
    }


    async sessionDelete(body: SessionDeleteReq): Promise<any> {
        body.permission = 'D';
        let res = await this.db.executeRef('realtime_insertupdate_session', body);
        if (res.success) {


            try {
                this.schedulerService.cancelJob(res.data[0][0].nSesid);
                this.schedulerService.cancelJob(`END_${res.data[0][0].nSesid}`);
                //     for (let x of res.data[0]) {
                //         this.setSchedular(x)
                //     }
            } catch (error) {
            }
            // A deleted session must not leave its Eclipse route behind — the
            // route alone blocks a new session for the case.
            try {
                await this.eclipseSession.removeEclipseRoute(body.nSesid);
            } catch (error) {
            }


            // try {
            //     for (let x of res.data[0]) {
            //         this.setSchedular(x)
            //     }
            // } catch (error) {
            // }
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_insertupdate_session', 'Failed to fetch', res)
        }
    }



    async sessionEnd(body: SessionDeleteReq): Promise<any> {
        body.permission = 'C';
        // D16 / spec 4.4: a venue (bEverEdge) or cut-mode (cApply 'C') session is not ended here. Its end
        // is a request (L -> S) and the dump, route removal and 'E' notification wait for the seal
        // (completeGatedSessionEnd). Every other session costs one provenance read and then runs today's
        // steps unchanged and in today's order. A failed read ends nothing, like a failed SP 'C'.
        const provenance = await this.completeness.provenance(body.nSesid);
        if (provenance.error) {
            return dbFailureReply(this.failureLog, 'session end provenance', 'Failed to fetch', provenance);
        }
        if (provenance.gated) {
            const requested = await this.requestGatedSessionEnd(body);
            if (requested) return requested;
        }
        let res = await this.db.executeRef('realtime_insertupdate_session', body);
        if (res.success) {
            if (Number(res.data?.[0]?.[0]?.msg) !== 1) return res.data?.[0] ?? [{ msg: -1, value: 'Session end was not confirmed' }];

            try {
                this.schedulerService.cancelJob(res.data[0][0].nSesid);
                this.schedulerService.cancelJob(`END_${res.data[0][0].nSesid}`);
                //     for (let x of res.data[0]) {
                //         this.setSchedular(x)
                //     }
            } catch (error) {
            }
            // Await the dump: a session must not report closed while its feed
            // was never persisted to data/dt_<nSesid>/.
            let dumped = false;
            try {
                dumped = await this.feedData.sessionEnd(body.nSesid);
                if (!dumped) {
                    console.error(`Feed dump FAILED for session ${body.nSesid} — feed not persisted to disk`);
                }
            } catch (error) {
                console.error(`Feed dump error for session ${body.nSesid}:`, error);
            }
            // A Home-managed Eclipse session leaves a bridge route behind;
            // remove it so the credential pair frees up for the next hearing.
            try {
                await this.eclipseSession.removeEclipseRoute(body.nSesid);
            } catch (error) {
            }
            try {
                this.ios["server"].emit('on-notification', { msg: 1, nSesid: res.data[0][0]["nSesid"], nCaseid: res.data[0][0]["nCaseid"], cStatus: 'E', ...(!dumped ? { draftReady: false } : {}) });
            } catch (error) {
            }

            if (!dumped) return { msg: -1, value: 'The session has ended, but its draft could not be persisted. Keep this view open and retry the end operation.', cCode: 'DRAFT_PERSIST_FAILED', sessionEnded: true, dumped: false };
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_insertupdate_session', 'Failed to fetch', res)
        }
    }

    /**
     * Spec 4.4 "End from the cloud" for a gated session: et_rtedge_session_end moves it L -> S and sets
     * cStatus 'C' (lane and liveness show "ended") in one locked step, the schedule is cancelled and the
     * venue box is told (c.assign{op:'end'}; its assignment pull is the guarantee). The feed dump, route
     * removal and on-notification 'E' are deferred to the seal: the cloud copy is not complete yet, so it
     * is never dumped here. Returns null when today's end path must run instead (the session is already
     * sealed, so the seal ran the end body and repeating it is harmless; or the SP says it is not gated).
     */
    private async requestGatedSessionEnd(body: SessionDeleteReq): Promise<any | null> {
        const end = await this.completeness.requestEnd(body.nSesid);
        if ('error' in end) {
            return dbFailureReply(this.failureLog, 'et_rtedge_session_end', 'Failed to fetch', end);
        }
        const row = end.row;
        if (Number(row.msg) !== 1) {
            return { msg: -1, value: row.value || 'Session not found', cCode: row.cCode || 'NOT_FOUND' };
        }
        if (!row.bGated || row.bSealed) return null;

        const nSesid = row.nSesid || body.nSesid;
        try {
            this.schedulerService.cancelJob(nSesid);
            this.schedulerService.cancelJob(`END_${nSesid}`);
        } catch (error) {
        }
        if (row.nEdgeid && this.edgeAssignPush) {
            try {
                await this.edgeAssignPush(row.nEdgeid, { op: 'end', nSesid });
            } catch (error) {
                console.error(`Venue end push failed for session ${nSesid} (the box still learns it on its next hello):`, error);
            }
        }
        return {
            msg: 1,
            value: row.cFeedSource === 'E'
                ? 'End requested: waiting for the venue box to upload'
                : 'End requested: waiting for the transcript to be sealed',
            pending: true,
            nSesid,
            cSyncState: row.cSyncState ?? 'S',
        };
    }

    /**
     * Spec 4.4 "Seal verified": the deferred half of a gated session's end. The seal handler (edge module)
     * calls it after et_rtedge_session_seal (or a forced close) succeeded. Runs today's end body with
     * sessionEnd's best-effort semantics: schedule cancel, feed dump (awaited), route removal, then
     * on-notification 'E'. Refuses, touching nothing, while the session is not K, W or F.
     */
    async completeGatedSessionEnd(nSesid: string, nCaseid?: string): Promise<any> {
        const sealed = await this.completeness.isSealed(nSesid);
        if (!sealed.sealed) {
            // A failed read is logged, never sent back (Realtime card R2).
            const failed = sealed.error ? dbFailureReply(this.failureLog, 'session seal read', 'Failed to fetch', sealed) : null;
            return {
                msg: -1,
                value: failed ? failed.value : 'The session is not sealed yet',
                cCode: failed ? 'UNVERIFIED' : 'NOT_SEALED',
                cSyncState: sealed.cSyncState ?? null,
            };
        }
        try {
            this.schedulerService.cancelJob(nSesid);
            this.schedulerService.cancelJob(`END_${nSesid}`);
        } catch (error) {
        }
        let dumped = false;
        try {
            dumped = await this.feedData.sessionEnd(nSesid);
            if (!dumped) {
                console.error(`Feed dump FAILED for session ${nSesid} — feed not persisted to disk`);
            }
        } catch (error) {
            console.error(`Feed dump error for session ${nSesid}:`, error);
        }
        try {
            await this.eclipseSession.removeEclipseRoute(nSesid);
        } catch (error) {
        }
        try {
            this.ios["server"].emit('on-notification', { msg: 1, nSesid, nCaseid, cStatus: 'E', ...(!dumped ? { draftReady: false } : {}) });
        } catch (error) {
        }
        if (!dumped) return { msg: -1, value: 'The session has ended, but its draft could not be persisted. Keep this view open and retry the end operation.', cCode: 'DRAFT_PERSIST_FAILED', sessionEnded: true, nSesid, dumped: false, cSyncState: sealed.cSyncState };
        return { msg: 1, value: 'Session end completed', nSesid, dumped, cSyncState: sealed.cSyncState };
    }


    // Symmetric to sessionEnd — local script calls this after creating a
    // session in its own SQLite. We only fan it out as an `on-notification`
    // socket event with cStatus='R' (Running) so live clients can update
    // their sidenav RT badge in real time. No DB write — the live realtime
    // DB doesn't store sessions originated by the local script.
    async sessionStart(body: { nSesid: string; nCaseid: string }): Promise<any> {
        try {
            this.ios["server"].emit('on-notification', { msg: 1, nSesid: body.nSesid, nCaseid: body.nCaseid, cStatus: 'R' });
        } catch (error) {
        }
        return { msg: 1, value: 'Notified' };
    }


    async setServer(body: setServerReq): Promise<any> {
        let res = await this.db.executeRef('realtime_setserver', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_setserver', 'Failed to fetch', res)
        }
    }


    async setSchedular(mdl) {
        // Schedule a new task
        // const jobId = this.schedulerService.scheduleTask(mdl.nSesid, mdl.dStartDt, async () => {
        //     let res = await this.db.executeRef('realtime_onnewtask_start', { nSesid: mdl.nSesid, cUnicuserid: mdl.cUnicuserid });
        //     if (res.success) {

        //     } else {

        //     }
        // });
    }


    async getServers(body: any): Promise<any> {
        let res = await this.db.executeRef('realtime_serverslist', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_serverslist', 'Failed to fetch', res)
        }
    }



    async serverBuilder(body: ServerBuilderReq): Promise<any> {
        let res = await this.db.executeRef('realtime_insertupdate_servers', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_insertupdate_servers', 'Failed to fetch', res)
        }
    }

    async postCreateUsers(body: createUserInterfaceReq): Promise<any> {
        let res = await this.db.executeRef('insert_rtusers', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'insert_rtusers', 'Failed to fetch insert_rtusers', res)
        }
    }



    async getTeamusers(body: userListReq): Promise<any> {
        let res = await this.db.executeRef('realtime_userlist', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_userlist', 'Failed to fetch', res)
        }
    }




    async getSearchUsers(body: SearchedUserListReq): Promise<any> {
        let res = await this.db.executeRef('realtime_users_search', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_users_search', 'Failed to fetch', res)
        }
    }





    async assignMent(body: assignMentReq): Promise<any> {
        let res = await this.db.executeRef('realtime_assignment', body);
        if (res.success) {
            console.log('ASSIGNED', res);
            // this.setNotifcation(res.data[0]);
            // Task 24: the write may have removed people from the session; open sockets are re-checked (everyone: the
            // SP does not say who was removed). Never awaited, never fails the request; the 60 s re-check is the guarantee.
            void announceCaseAccessChanged(this.kafka, res.data?.[0]?.[0]?.nCaseid ?? (body as any)?.nCaseid, []);

            this.sessionSchedular(res.data[0][0]);

            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_assignment', 'Failed to fetch', res)
        }
    }


    sessionSchedular(mdl) {
        try {
            if (mdl.nSesid) {
                this.schedulerService.cancelJob(mdl.nSesid);
                this.schedulerService.cancelJob(`END_${mdl.nSesid}`);
                const startAt = this.toServerLocal(mdl.dDate, mdl.cTimezone);
                const endAt = this.toServerLocal(mdl.dEnddt, mdl.cTimezone);
                const jobId = this.schedulerService.scheduleTask(mdl.nSesid, startAt, async () => {
                    try {
                        console.log('Checking running session')
                        this.checkrunningSessions({ nSesid: mdl.nSesid });
                    } catch (error) {
                    }
                })
                const job2Id = this.schedulerService.scheduleTask(`END_${mdl.nSesid}`, endAt, async () => {
                    try {
                        console.log('Ending session')
                        this.sessionEnd({ nSesid: mdl.nSesid, permission: 'C' });

                        // this.ios["server"].emit('on-notification', { msg: 1, nSesid: res.data[0][0]["nSesid"], cStatus: 'E' });
                    } catch (error) {
                    }
                })

            }
        } catch (error) {

        }
    }


    async getTodaySessions(body: any): Promise<any> {
        console.log('\n\n\n\n getTodaySessions realtime_todays_sessions', body)
        let res = await this.db.executeRef('realtime_todays_sessions', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_todays_sessions', 'Failed to fetch', res)
        }
    }

    async getTodayServers(body: any): Promise<any> {
        let res = await this.db.executeRef('realtime_connection_servers', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_connection_servers', 'Failed to fetch', res)
        }
    }

    async insertConnectivityLog(body: any): Promise<any> {
        let res = await this.db.executeRef('realtime_insertupdate_rtconnectivitylogs', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_insertupdate_rtconnectivitylogs', 'Failed to fetch', res)
        }
    }
    async deleteConnectivityLog(body: any): Promise<any> {
        let res = await this.db.executeRef('realtime_insertupdate_rtconnectivitylogs', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_insertupdate_rtconnectivitylogs', 'Failed to fetch', res)
        }
    }


    async checkrunningSessions(body: any): Promise<any> {
        let res = await this.db.executeRef('realtime_update_running_session', body);
        if (res.success) {

            try {
                this.ios["server"].emit('on-notification', { msg: 1, nSesid: res.data[0][0]["nSesid"] });

            } catch (error) {

            }
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_update_running_session', 'Failed to fetch', res)
        }
    }


    async getConnectivityLog(body: any): Promise<any> {
        let res = await this.db.executeRef('realtime_get_connectivityLogs', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_get_connectivityLogs', 'Failed to fetch', res)
        }
    }



    async setNotifcation(data) {
        try {

            let res = await this.db.executeRef('realtime_notification_users', { nSesid: data[0].nSesid });

            if (res.data[0].length > 0) {
                for (let x of res.data[0]) {
                    x.isRealtime = true;
                    this.firebaseService.emit(x)
                }
            }
        } catch (error) {

        }
    }


    async getCaseList(body: CaseListReq): Promise<any> {
        // body.dDate = this.dateTimeService.getCurrentTime();
        let res = await this.db.executeRef('realtime_caselist', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_caselist', 'Failed to fetch', res)
        }
    }


    async getTranscriptfiles(body: TranscriptFileReq): Promise<any> {
        // body.dDate = this.dateTimeService.getCurrentTime();
        let res = await this.db.executeRef('realtime_transcriptfiles', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_transcriptfiles', 'Failed to fetch', res)
        }
    }




    /*
     * Case-scoped reads (casedetail, sectiondetail, bundle, filedata, getDocinfo): a global admin or a
     * member of the case the row belongs to (TeamRelation). Anyone else gets the route's own empty
     * answer and no SP runs (et_get_filedata would also write a RecentFiles row). Neither frontend
     * calls these on realtime-server; the venue app serves its own copies. With DOC_ACCESS_GUARD_ENABLED
     * 'true', filedata and docinfobytab also ask the open-document gate (callerCanOpenFile, S2 Phase 2);
     * getDocinfo needs none: et_individual_doc_info leaves out documents the caller may not see.
     */

    async caseDetailAsCaller(query: caseDetailSEC, user: RealtimeUser | undefined): Promise<any> {
        if (!(await callerIsOnCase(this.db, user, query?.nCaseid))) return [];
        return this.caseDetail(query);
    }

    async sectionDetailAsCaller(query: sectionDetailSEC, user: RealtimeUser | undefined): Promise<any> {
        if (!(await callerIsOnCase(this.db, user, () => caseOf(this.db, CASE_OF_SECTION_SQL, query?.nSectionid)))) return [];
        return this.sectionDetail(query);
    }

    async bundleDetailAsCaller(query: bundleDetailSEC, user: RealtimeUser | undefined): Promise<any> {
        if (!(await callerIsOnCase(this.db, user, () => caseOf(this.db, CASE_OF_BUNDLE_SQL, query?.nBundleid)))) return [];
        return this.bundleDetail(query);
    }

    /**
     * et_get_filedata finds the file by cTab within nCaseid whenever coalesce(cTab,'') != '' (so even
     * for a blank tab, which is not trimmed first), else by nBundledetailid: check the case it will
     * actually read from.
     */
    async getFiledataAsCaller(body: filedataReq, user: RealtimeUser | undefined): Promise<any> {
        const byTab = body?.cTab !== undefined && body?.cTab !== null && String(body.cTab) !== '';
        const nCaseid = byTab ? body?.nCaseid : () => caseOf(this.db, CASE_OF_BUNDLE_DETAIL_SQL, body?.nBundledetailid);
        if (!(await callerIsOnCase(this.db, user, nCaseid))) return [];
        if (this.docAccessGuard && !(await this.callerCanOpenFile(user, body))) return [];
        return this.getFiledata(body);
    }

    /**
     * S2 Phase 2 (2026-12-16): DOC_ACCESS_GUARD_ENABLED 'true', the switch coreapi reads for bundles/filedata, also turns
     * on the open-document gate for session/filedata and session/docinfobytab. Anything else is off.
     */
    private get docAccessGuard(): boolean {
        return typeof this.config?.get === 'function' && this.config.get('DOC_ACCESS_GUARD_ENABLED') === 'true';
    }

    /**
     * et_can_access_filedata for the token user about the document(s) the reader SP would return: by tab within nCaseid
     * when cTab is set (et_get_filedata's rule; the gate requires every document with that tab to be open), else by id.
     * Only an answer row with allowed === true opens; a failed or thrown call, or any other answer, refuses. Runs after
     * the case-membership check, also for a global admin (a file hide binds a super admin too).
     */
    private async callerCanOpenFile(user: RealtimeUser | undefined, q: { nBundledetailid?: string; cTab?: string; nCaseid?: string } | undefined): Promise<boolean> {
        const byTab = q?.cTab !== undefined && q?.cTab !== null && String(q.cTab) !== '';
        const params = byTab
            ? { nMasterid: user?.userId, cTab: q.cTab, nCaseid: q?.nCaseid }
            : { nMasterid: user?.userId, nBundledetailid: q?.nBundledetailid };
        try {
            const res = await this.db.executeRef('can_access_filedata', params);
            return res?.success === true && res.data?.[0]?.[0]?.allowed === true;
        } catch (error) {
            this.failureLog.warn(`can_access_filedata failed: ${(error as Error)?.message ?? error}`);
            return false;
        }
    }

    async getDocinfoAsCaller(query: DocinfoReq, user: RealtimeUser | undefined): Promise<any> {
        if (!(await callerIsOnCase(this.db, user, () => caseOf(this.db, CASE_OF_BUNDLE_DETAIL_SQL, query?.nBundledetailid)))) {
            return { msg: -1, value: 'Failed ' };
        }
        return this.getDocinfo(query);
    }

    /**
     * GET session/docinfobytab: the file (id, name, storage path) at tab cTab of nCaseid, i.e. filedata's
     * by-tab lookup without the RecentFiles write, so the same rule. A refusal gets the route's failure
     * shape and no SP runs. No frontend or venue caller.
     */
    async getDocInfobyTabAsCaller(query: DocInfoReq, user: RealtimeUser | undefined): Promise<DocInfoRes> {
        if (!(await callerIsOnCase(this.db, user, query?.nCaseid))) return { msg: -1, value: 'Failed to fetch' };
        if (this.docAccessGuard && !(await this.callerCanOpenFile(user, query))) return { msg: -1, value: 'Failed to fetch' };
        return this.getDocInfobyTab(query);
    }

    /**
     * GET session/transcriptfiles: every file (name, storage path) in nCaseid's transcript section, the
     * bundle list above for one section. Same rule; anyone else gets []. No live caller (the legacy
     * call is commented out).
     */
    async getTranscriptfilesAsCaller(body: TranscriptFileReq, user: RealtimeUser | undefined): Promise<any> {
        if (!(await callerIsOnCase(this.db, user, body?.nCaseid))) return [];
        return this.getTranscriptfiles(body);
    }

    async caseDetail(query: caseDetailSEC): Promise<any> {
        let res = await this.db.executeRef('upload_getcasedetail', query);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'upload_getcasedetail', 'Creation failed', res)
        }
    }

    async sectionDetail(query: sectionDetailSEC): Promise<any> {
        let res = await this.db.executeRef('upload_getsectiondetail', query);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'upload_getsectiondetail', 'Creation failed', res)
        }
    }

    async bundleDetail(query: bundleDetailSEC): Promise<any> {
        let res = await this.db.executeRef('upload_getbundledetail', query);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'upload_getbundledetail', 'Creation failed', res)
        }
    }

    async checkForDuplicate(body: bundleDetailSEC): Promise<any> {
        let res = await this.db.executeRef('upload_checkduplicacy', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return dbFailureReply(this.failureLog, 'upload_checkduplicacy', 'Creation failed', res)
        }
    }

    async publishFile(body: publishSEC): Promise<any> {
        let res = await this.db.executeRef('upload_filestatus', body);
        if (res.success) {
            return res.data[0][0];
        } else {
            return dbFailureReply(this.failureLog, 'upload_filestatus', 'Creation failed', res)
        }
    }

    async emitMsg(value: any) {
        let User = await this.user.getUserSocket(value.data.nMasterid);
        if (User) {
            console.log('Sending message to user', User, value);
            this.ios["server"].to(User).emit("upload-messages", value);
        } else {
            console.log('Enable to send user not found', value)
            //error to send user not found
        }
    }

    async readJsonFromFile(filePath: string): Promise<any> {
        try {
            // Read file content
            const fileContent = await this.readFileAsync(filePath, 'utf8');

            // Parse JSON string to an object
            return JSON.parse(fileContent);
        } catch (error) {
            // console.error('Error reading JSON from file:', error);
            return null;
        }
    }

    /**
     * GET session/realtimedatabysesid: the session's whole transcript, only for a caller who can see
     * the session under the socket membership rule (RSessionDetail assignment, case TeamRelation or
     * global admin; deleted sessions excluded). Anyone else gets the route's normal "no data" answer,
     * not a 403, so the legacy transcript viewer on /individual/doc and the file explorer is not
     * redirected to its dashboard; no file or annotation is read for them.
     *
     * R3-001: while the session is live (LIVE_SESSIONS_SQL: live status, started within the window) the
     * transcript is only reachable through the RT page, so a member gets { msg: -2, code: 'LIVE_SESSION' }
     * before any file, feed or annotation read. A global admin still reads it. A venue box's edge-token
     * request (`viaEdgeToken`, req.edge) is exempt: the box's feed card reads the day-long live session
     * through this route (rt-route-manifest `session.transcript`). feed/pages/* is not gated: the RT page's
     * live-feed recovery uses it.
     */
    async getRealtimeSessionDataAsCaller(mdl: userSesionData, user: RealtimeUser | undefined, viaEdgeToken = false) {
        if (!(await callerCanSeeSession(this.db, user, mdl?.nSesid))) return { msg: -1 };
        if (user?.isAdmin !== true && !viaEdgeToken && (await sessionIsLive(this.db, mdl.nSesid))) {
            return { msg: -2, code: 'LIVE_SESSION' };
        }
        return this.getRealtimeSessionData(mdl);
    }

    async getRealtimeSessionData(mdl: userSesionData) {
        debugger;
        const transPath = `${this.config.get('REALTIME_PATH')}s_${mdl.nSesid}.json`;
        try {
            let data: any[] = null;
            // Published coordinates ('A') only apply to the published transcript
            // file; the fallback stores keep the original live page numbering ('N').
            let cTranscript: 'A' | 'N' = 'A';

            if (fs.existsSync(transPath)) {
                data = await this.readJsonFromFile(transPath);
            } else {
                // Fallback chain for closed-but-unpublished sessions: the feed
                // lives as raw tuple pages in data/dt_<nSesid>/ (written by the
                // live flusher + session-end dump); s_<nSesid>.json exists only
                // after the transcript publish step.
                cTranscript = 'N';
                // Memory first (same precedence as feed.service/gateway): the
                // live flusher creates data/dt_<nSesid>/ DURING a session, so
                // the folder existing no longer means the session is closed —
                // disk lags memory by a flush interval.
                if (this.feedData.checkSessionExists(mdl.nSesid)) {
                    const sessionData = await this.feedData.readSessionData(mdl.nSesid);
                    data = this.conversionJs.pagesFromSessionMap(sessionData);
                } else {
                    const feedDir = path.join('data', `dt_${mdl.nSesid}`);
                    if (fs.existsSync(feedDir)) {
                        data = this.conversionJs.processDirectory(feedDir, true);
                    }
                }
            }

            if (!data || !data.length) {
                return { msg: -1 }
            }

            if (data.length) {

                const annotations = await this.issueService.getAnnotationOfPages({ nSessionid: mdl.nSesid, nUserid: mdl.nUserid, nCaseid: mdl.nCaseid, cTranscript });
                // console.log('\n\n\n\n\n annotations', annotations, '\n\n\n\n\n\n');
                debugger;

                try {


                    const issuedetails = annotations[0] || [];
                    const hyperlinks = annotations[1] || [];

                    const finalIssueDetail = [];


                    try {

                        for (let x of issuedetails) {
                            if (x.cordinates && x.cordinates.length) {
                                const obj = { ...x };
                                const pages = [...new Set(x.cordinates.map(a => a.p) || [])];
                                for (let p of pages) {
                                    const cordinates = x.cordinates.filter(a => a.p == p);
                                    obj.pageIndex = p;
                                    obj.cordinates = cordinates;
                                    finalIssueDetail.push({ ...obj });
                                }
                            }
                        }
                    } catch (error) {

                    }




                    if (finalIssueDetail?.length || hyperlinks?.length) {
                        for (let x of data) {
                            x.hyperlinks = [];
                            x.annotations = [];
                            if (finalIssueDetail.length) {
                                x.annotations.push(...finalIssueDetail.filter(a => a.pageIndex == x.page));
                            }
                            if (hyperlinks.length) {
                                x.hyperlinks.push(...hyperlinks.filter(a => a.cPageno == x.page));
                            }
                        }
                    }
                } catch (error) {

                }

            }

            // Spec 4.4 / section 7: uploadPending while a venue or cut-mode session is 'L' or 'S'. Only the
            // unpublished stores (live memory, data/dt_) can be behind the venue box: a published
            // s_<nSesid>.json passed the publish gate, so that branch reads nothing more. A session that
            // is not gated gets today's answer, without the key.
            if (cTranscript === 'N') {
                const pending = await this.completeness.uploadPending(mdl.nSesid);
                if (pending.error) {
                    console.error(`realtimedatabysesid: upload state of session ${mdl.nSesid} unknown: ${pending.error}`);
                }
                if (pending.gated) {
                    return { msg: 1, data, uploadPending: pending.uploadPending === true };
                }
            }

            return { msg: 1, data }
        } catch (error) {
        }
        return { msg: -1 }
    }

    async updateTranscriptStatus(body: updateTransStatusMDL): Promise<any> {
        let gate: CompletenessVerdict | null = null;
        if (body.cFlag == 'P') {
            console.log('Starting transfer', body);
            try {
                const filePath = `${this.config.get('ASSETS')}doc/case${body.nCaseid}/s_${body.nSesid}.TXT`;
                if (!fs.existsSync(filePath)) {
                    return { msg: -1, value: 'File Not found' }
                }

                // D16 publish gate (spec 4.4 call site): the transfer reads the session's live marks and feed,
                // so a venue session publishes only once complete (every part, O-4). Ungated: one read, no SP.
                gate = await this.completeness.assertTranscriptComplete(body.nSesid, 'publish', {
                    nMasterid: body.nUserid,
                    acknowledgeWarnings: acknowledgementRequested(body),
                });
                if (!gate.ok) {
                    return toBlockedResponse(gate);
                }

                const resolvedPath = path.resolve(this.config.get('ANNOT_TRANSFER_DIR'));
                if (!fs.existsSync(resolvedPath)) {
                    fs.mkdirSync(resolvedPath, { recursive: true });
                }


                const resolvedPath2 = path.resolve(this.config.get('REALTIME_PATH'));
                if (!fs.existsSync(resolvedPath2)) {
                    fs.mkdirSync(resolvedPath2, { recursive: true });
                }

                await this.annotTransfer.startTransfer(body.nSesid, filePath, body.cProtocol);

            } catch (error) {
                console.log('Error-', error);
                return dbFailureReply(this.failureLog, 'updateTranscriptStatus', 'File Not found', error)
            }

        }
        let res = await this.db.executeRef('realtime_transcript_upload_status', body);
        if (res.success) {
            return gate?.gated ? { ...res.data[0][0], completeness: completenessSummary(gate) } : res.data[0][0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_transcript_upload_status', 'Creation failed', res)
        }
    }

    async getDocInfobyTab(query: DocInfoReq): Promise<DocInfoRes> {
        let res = await this.db.executeRef('realtime_docinfo_by_tab', query);
        if (res.success) {
            return res.data[0][0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_docinfo_by_tab', 'Failed to fetch', res)
        }
    }


    async syncSessionData(query: synsSessionsMDL): Promise<any> {
        let res = await this.db.executeRef('realtime_sync_sessions', query);
        if (res.success) {
            const failedDumps: string[] = [];
            try {
                const listOfSessions = res.data[0][0]["jUpdatedSessions"] || [];
                if (listOfSessions && listOfSessions.length) {
                    // D16 / spec 4.4: the legacy venue sync never ends a venue or cut-mode session: no dump of
                    // its incomplete cloud copy, no route removal, no 'E' (its seal does those). One provenance
                    // read covers every session the sync reports closed; a failed read ends none of them this
                    // time (fail closed, like a failed sync SP). Every other step keeps today's order.
                    const closed = listOfSessions.filter((x) => x?.cRStatus == 'C').map((x) => x.nSesid);
                    const provenance = closed.length ? await this.completeness.gatedAmong(closed) : null;
                    for (let x of listOfSessions) {
                        if (x.cRStatus == 'C') {
                            console.log('SESSION COMPLETE ')
                            if (provenance?.error || provenance?.gated.has(String(x.nSesid ?? '').toLowerCase())) {
                                console.error(`Session sync: end of session ${x.nSesid} skipped (${provenance.error ? `provenance read failed: ${provenance.error}` : 'venue or cut-mode session, it ends at its seal'})`);
                                continue;
                            }
                            let dumped = false;
                            try { dumped = await this.feedData.sessionEnd(x.nSesid); }
                            catch (error) { console.error(`Feed dump error for session ${x.nSesid}:`, error); }
                            if (!dumped) failedDumps.push(x.nSesid);
                            try {
                                this.schedulerService.cancelJob(x.nSesid);
                                this.schedulerService.cancelJob(`END_${x.nSesid}`);
                            } catch (error) {
                            }
                            try {
                                await this.eclipseSession.removeEclipseRoute(x.nSesid);
                            } catch (error) {
                            }
                            try {
                                this.ios["server"].emit('on-notification', { msg: 1, nSesid: x.nSesid, cStatus: 'E', ...(!dumped ? { draftReady: false } : {}) });
                            } catch (error) {
                            }

                        } else {

                            this.sessionSchedular(x);
                        }
                    }
                }
            } catch (error) {
            }
            if (failedDumps.length) return { ...res.data[0][0], msg: -1, cCode: 'DRAFT_PERSIST_FAILED', sessionEnded: true,
                value: 'The session has ended, but its draft could not be persisted. Keep this view open and retry the end operation.', failedSessionIds: failedDumps };
            return res.data[0][0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_sync_sessions', 'Failed to fetch', res)
        }
    }


    async getallusers(query: any): Promise<any> {
        let res = await this.db.executeRef('realtime_sync_allusers', query);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_sync_allusers', 'Failed to fetch', res)
        }
    }


    async syncFeedData(body: any): Promise<any> {
        // console.log('Data Rec', body)

        try {
            if (body.nSesid) {
                // Both values become path segments under data/: a UUID session and plain *.json names only.
                if (!isUuid(body.nSesid)) return { msg: -1, value: 'Invalid session id' };
                const folderPath = `data/dt_${body.nSesid}`;
                await fss.mkdir(folderPath, { recursive: true });
                const data = body.jData || [];
                for (const [fileName, fileData] of data) {
                    if (!isSafeBasename(fileName)) {
                        console.warn('syncFeedData: skipped an unsafe file name for session', body.nSesid);
                        continue;
                    }
                    if (fileName.endsWith('.json')) {
                        const filePath = path.join(folderPath, fileName);
                        const fileContent = JSON.stringify(fileData, null, 2); // Pretty print JSON with 2-space indentation
                        await fss.writeFile(filePath, fileContent, 'utf-8');
                    }
                }

                console.log('Files written successfully');
            }
        } catch (error) {
            console.log('Error', error);
        }

        return { msg: 1, value: 'Success' }
    }


    async joiningLog(body: logJoinReq): Promise<any> {
        let res = await this.db.executeRef('realtime_insertlog', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_insertlog', 'Failed to fetch insert_rtusers', res)
        }
    }

    /**
     * POST session/log/join: the HTTP caller logs itself joining or leaving a session. The caller must
     * be able to see the session under the socket membership rule (RSessionDetail assignment, case
     * TeamRelation or global admin; deleted sessions excluded); otherwise nothing is written and the
     * route's normal failure shape comes back. The row is always the token user's own. The socket
     * gateway calls joiningLog directly after its own membership check.
     */
    async joiningLogAsCaller(body: logJoinReq, user: RealtimeUser | undefined): Promise<any> {
        if (!user?.userId || !(await callerCanSeeSession(this.db, user, body?.nSesid))) {
            return { msg: -1, value: 'Failed to fetch insert_rtusers', error: 'Not permitted for this session' };
        }
        return this.joiningLog({ ...body, nUserid: user.userId });
    }



    async getRtsessions(body: RTLogsReq): Promise<any> {
        let res = await this.db.executeRef('realtime_sessions_bycaseid', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_sessions_bycaseid', 'Failed to fetch ', res)
        }
    }


    async getRTSessionUsers(body: RTLogsSessionUserReq): Promise<any> {
        let res = await this.db.executeRef('realtime_sessions_users_bycaseid', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_sessions_users_bycaseid', 'Failed to fetch ', res)
        }
    }

    async getRTlogs(body: RTLogsUserLGReq): Promise<any> {
        let res = await this.db.executeRef('realtime_logs_list', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_logs_list', 'Failed to fetch ', res)
        }
    }



    async exportLogExcel(body: RTLogsReq): Promise<any> {
        let res = await this.db.executeRef('realtime_export_logs', body);
        if (res.success) {
            const ExportData = res.data[0] || [];
            if (ExportData?.length) {

                const workbook = new ExcelJS.Workbook();
                const worksheet = workbook.addWorksheet('Data');
                let Columns = [];
                Object.keys(ExportData[0]).forEach((key, index) => {
                    Columns.push({ header: key, key: key, width: key == 'File name' ? 40 : 20 })
                })
                worksheet.columns = Columns;
                worksheet.addRows(ExportData);
                // const buffer = await workbook.xlsx.writeBuffer();
                // Define the file path
                const filePath = path.resolve(this.tempFilePath, `case${body.nCaseid}/logs-report.xlsx`);
                // Ensure the directory exists
                const exportFilePath = `export-excel/case${body.nCaseid}/logs-report.xlsx`;
                if (!fs.existsSync(path.dirname(filePath))) {
                    fs.mkdirSync(path.dirname(filePath), { recursive: true });
                }
                // Write the file to the directory
                await workbook.xlsx.writeFile(filePath);
                return { msg: 1, value: 'Exported', path: exportFilePath };
            }
            return { msg: -1, value: 'Log not found for export' };
        } else {
            return dbFailureReply(this.failureLog, 'realtime_export_logs', 'Failed to export ', res)
        }
    }




    async getFiledata(body: filedataReq): Promise<filedataRes> {
        let res = await this.db.executeRef('get_filedata', body);
        if (res.success) {
            return res.data[0];
        } else {
            return dbFailureReply(this.failureLog, 'get_filedata', 'Failed to fetch', res)
        }
    }


    async getDocinfo(query: DocinfoReq): Promise<any> {
        let res = await this.db.executeRef('individual_doc_info', query);
        if (res.success) {
            try {
                return res.data[0][0];
            } catch (error) {
                return dbFailureReply(this.failureLog, 'individual_doc_info', 'Failed ', res)
            }
        } else {
            return dbFailureReply(this.failureLog, 'individual_doc_info', 'Failed ', res)
        }
    }


    async getActiveSession(query: ActiveSessionReq): Promise<any> {
        let res = await this.db.executeRef('realtime_get_active_session', query, this.realtimeSchema);
        if (res.success) {
            try {
                return res.data[0][0];
            } catch (error) {
                return dbFailureReply(this.failureLog, 'realtime_get_active_session', 'Failed ', res)
            }
        } else {
            return dbFailureReply(this.failureLog, 'realtime_get_active_session', 'Failed ', res)
        }
    }

    /**
     * GET session/activesession/detail (Task 20 fix round 3, F3; owner 2026-12-05 "Implement consistent session
     * authorisation"): the by-id session-open rule first, as session/realtimedatabysesid: callerCanSeeSession over
     * SESSION_ACCESS_SQL for the token user (a platform admin, a person assigned to the session, or an ACTIVE team
     * member of its case, none past the access limit; a deleted session, a non-UUID id or a failed look-up refused).
     * A refused caller gets this route's failure body and et_realtime_sessiondata never runs. A venue box's relayed
     * request (`session.detail`, a person's edge token) is checked the same way, after the edge-token authenticator.
     */
    async getActiveSessionDetailAsCaller(query: ActiveSessionDetailReq, user: RealtimeUser | undefined): Promise<any> {
        if (!(await callerCanSeeSession(this.db, user, query?.nSesid))) return { msg: -1, value: 'Failed to fetch' };
        return this.getActiveSessionDetail(query);
    }

    async getActiveSessionDetail(query: ActiveSessionDetailReq): Promise<any> {
        const res = await this.db.executeRef('realtime_sessiondata', query, this.realtimeSchema);
        if (res.success) {
            try {
                if (res.data[0].length) {
                    // Same isTrans (canonical OR expression) instead of raw
                    // cStatus — see getSessiondataV2 above for the rationale.
                    const obj = await this.getFilesCount(res.data[0][0].nSesid, res.data[0][0]?.isTrans)
                    res.data[0][0] = { ...res.data[0][0], maxNumber: obj.maxNumber, pageRes: obj.pageRes }
                }
            } catch (error) {
            }

            return res.data[0][0];
        } else {
            return dbFailureReply(this.failureLog, 'realtime_sessiondata', 'Failed to fetch', res)
        }

    }

}
