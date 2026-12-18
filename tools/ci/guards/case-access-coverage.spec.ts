import 'reflect-metadata';
import * as fs from 'fs';
import * as path from 'path';
import { ROUTE_ARGS_METADATA } from '@nestjs/common/constants';
import { RouteParamtypes } from '@nestjs/common/enums/route-paramtypes.enum';
import { getMetadataStorage } from 'class-validator';
import { collectRouteHandlers } from '@app/global/utility/http-surface/route-inventory';
import { isCaseAccessExempt } from '@app/global/case-access';
import { CASE_REF_KEYS, caseAccessAssignmentRouteOf, caseAccessSessionRouteOf } from '@app/permissions';
import { CoreapiModule } from 'apps/coreapi/src/coreapi.module';
import { RealtimeServerModule } from 'apps/realtime-server/src/realtime-server.module';
import { IndexModule } from 'apps/indexapi/src/indexapi.module';
import { PresentationModule } from 'apps/presentation/src/presentation.module';
import { DownloadapiModule } from 'apps/downloadapi/src/downloadapi.module';
import { PaginationModule } from 'apps/pagination/src/pagination.module';
import { HyperlinkModule } from 'apps/hyperlink/src/hyperlink.module';
import { SfuModule } from 'apps/sfu/src/sfu.module';
import { DownloadModule } from 'apps/download/src/download.module';
import { ExportModule } from 'apps/export/src/export.module';
import { UploadModule } from 'apps/upload/src/upload.module';

/*
 * Per-case access limit: which routes of which app the limit reaches, and how. The classification is committed in
 * case-access-coverage.json ({ app: { "METHOD /path": class } }); a new route (or a changed DTO) that moves a route
 * between classes fails here until the JSON is rewritten (CASE_ACCESS_COVERAGE_WRITE=1) and reviewed in git.
 *
 *   direct    the route reads a request key naming a case (nCaseid / jCaseids) in its body or query, and the app
 *             runs CaseAccessInterceptor (JWT apps), which refuses an ended caller
 *   resolved  the same, for another CASE_REF_KEYS key (nBundledetailid, nSesid, nExportid ...): the interceptor's gate
 *             looks the case up; or, in the helper apps (HELPER_APPS), the handler runs one of the case-limit helpers;
 *             or, in any app, a service the handler calls runs one (EXPLICIT_CHECKS: its file must contain the call)
 *   none      listed in NO_CASE below, or exempt by the interceptor itself (CASE_ACCESS_EXEMPT_PATHS): no case
 *   uncovered everything else. An uncovered route is NOT checked by the limit. Each is a known gap the owner decides on.
 *
 * Blind spots, on purpose not hidden: only a DTO property that carries a class-validator or @ApiProperty decorator
 * is visible at run time (a DTO with bare properties, an interface, `any`, Record<..> reads as "no key", so the
 * route is uncovered); a case id that arrives only as a URL path parameter, a header, or a multipart field is never
 * read by the interceptor, so such a route is uncovered unless a helper covers it; `direct` says the DTO NAMES the
 * key, not that every request carries a valid one (a request without it passes the interceptor, as designed).
 */

const JSON_PATH = path.join(__dirname, 'case-access-coverage.json');
const REPO = path.resolve(__dirname, '..', '..', '..');

type Coverage = 'direct' | 'resolved' | 'none' | 'uncovered';
type CoverageFile = Record<string, Record<string, Coverage>>;

/** Apps whose root module provides CaseAccessInterceptor (the apps' module specs pin that). */
const INTERCEPTED = new Set(['coreapi', 'realtime-server', 'indexapi', 'presentation', 'downloadapi', 'pagination', 'hyperlink', 'sfu', 'download', 'export']);
/** Apps whose handlers also run explicit case-limit helpers (download and export also run the interceptor, for the shared /common and /email routes; upload runs none). */
const HELPER_APPS = new Set(['download', 'export', 'upload', 'downloadapi']);

const APPS: Record<string, unknown> = {
  coreapi: CoreapiModule,
  'realtime-server': RealtimeServerModule,
  indexapi: IndexModule,
  presentation: PresentationModule,
  downloadapi: DownloadapiModule,
  pagination: PaginationModule,
  hyperlink: HyperlinkModule,
  sfu: SfuModule,
  download: DownloadModule,
  export: ExportModule,
  upload: UploadModule,
};

/** The helpers that refuse an ended caller (the auth access files of download, export and upload). */
const LIMIT_HELPERS = [
  'assertJobAccess\\)?\\([^)]*this\\.gate', // downloadapi job routes: assertJobAccess(db, user, id, { gate, isAdmin }) applies the limit
  'assertCaseWithinLimit', 'assertKeyWithinLimit',
  'assertExportKeyWithinLimit', 'assertExportRerunWithinLimit', 'assertDataExportWithinLimit',
  'assertUploadWithinLimit',
];

/**
 * Routes whose handler hands the check to a service (the handler body never names a helper): the service file must
 * still contain the call, so a removed check fails here. { app: { route: [file, text, ...more texts] } }: every text
 * must be in the file (more than one where one route takes several paths, as navigation/sharedusers' three types).
 */
const CHUNKS_SERVICE = 'apps/upload/src/services/chunks-upload/chunks-upload.service.ts';
const LOAD_FILE_ORIGINAL_SERVICE = 'apps/upload/src/services/upload-records/upload-load-file-original.service.ts';
const UPLOAD_CANCEL_SERVICE = 'apps/upload/src/services/upload-records/upload-cancel.service.ts';
const UPLOAD_LOAD_FILE_SERVICE = 'apps/upload/src/services/upload-records/upload-load-file.service.ts';
const CASEACTIVITY_SERVICE = 'apps/coreapi/src/services/caseactivity/caseactivity.service.ts';
const DRAFT_RECOVERY_SERVICE = 'apps/coreapi/src/services/draft-recovery/draft-recovery.service.ts';
const COREAPI_FACT_SERVICE = 'apps/coreapi/src/services/fact/fact.service.ts';
const COREAPI_FACT_TEAM_MULTI = "kept = new Set((await teamCaseObjectIds(this.gate, this.db, 'fact', nMasterid, visible, FACT_OWN_WORK)).kept);";
const COREAPI_FACT_TEAM_READ: [string, ...string[]] = [
  'await assertCanReadFactAsTeam(this.gate, this.db, query.nMasterid, query.nFSid, FACT_TEAM_REFUSED);',
  'const access = await this.factListReadAccess(query);',
];
/**
 * Task 20 fix round 3 (B2): the shared team-read helpers (@app/global/case-access case-object-team-read.ts) behind the
 * FACT / DocLink detail reads and navigation/sharedusers 'F'. Every branch must keep its access-limit call (checked in
 * the last test below; behaviour in case-object-team-read.spec.ts).
 */
const CASE_OBJECT_TEAM_READ = 'libs/global/src/case-access/case-object-team-read.ts';
const ASSIGN_CONTROLLER = 'apps/coreapi/src/controllers/assign/assign.controller.ts';
const ASSIGN_TEAM_READ = "return await teamCaseObjectIds(this.gate, this.db, 'document', query?.nMasterid, ids, DOCUMENT_SESSION_ASSIGNED_SQL);";
const ASSIGN_TEAM_WRITE = "await assertCanChangeCaseObjectsAsTeam(this.gate, this.db, 'document', nMasterid, ids, DOCUMENT_SESSION_ASSIGNED_SQL, DOCS_CHANGE_REFUSED);";
const REALTIME_FACT_SERVICE = 'apps/realtime-server/src/services/fact/fact.service.ts';
const REALTIME_FACT_TEAM_LIST: [string, ...string[]] = [
  'if (!(await this.callerCanReadFactAsTeam(query))) return',
  'await assertCanReadFactAsTeam(this.gate, this.db, query.nMasterid, query.nFSid, FACT_NOT_VIEWABLE);',
];
const REALTIME_CASE_TEAM_FACTSHEET = 'apps/realtime-server/src/services/factsheet/case-team-factsheet.service.ts';
const REALTIME_FACTSHEET_TEAM = 'await assertCanReadFactAsTeam(this.gate, this.db(), caller?.userId, query?.nFSid, FACT_NOT_VIEWABLE);';
const DOCLINK_DELETE_TEAM = "await assertCanChangeCaseObjectsAsTeam(this.gate, this.db(), 'docLink', caller?.userId, [body?.nDocid], DOCLINK_OWNER_SESSION_ASSIGNED_SQL, DOCLINK_DELETE_REFUSED);";
const QUICK_MARK_DELETE_TEAM = "await assertCanChangeCaseObjectsAsTeam(this.gate, this.db, 'quickMark', userId, existing, QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL, QUICK_MARK_DELETE_REFUSED);";
const QUICK_MARK_EXISTING_CALL = 'const existing = await this.existingQuickMarks(nHids as readonly string[]);';
const QUICK_MARK_DELETE_CALL = 'await this.assertCanDeleteQuickMarksAsTeam(body.nMasterid, [body.nHid]);';
const REALTIME_CASE_TEAM_DOCLINK = 'apps/realtime-server/src/services/doclink/case-team-doclink.service.ts';
const REALTIME_DOCLINK_TEAM_READ = 'return await teamReadableDocLinkIds(this.gate, this.db(), caller?.userId, ids);';
const CASE_OBJECT_TEAM_READ_LIMITS = [
  "await assertCanReadCaseObjects(gate, db, userId, [{ kind: 'fact', ids: [id] }], refused);",
  'await assertOwnFactBySessionAssignment(db, gate, userId, id, refused);',
  'await assertCaseAccessLimit(gate, db, nMasterid, [{ nCaseid: row.nCaseid.toLowerCase() }], undefined, false, OWN_WORK_LIMIT);',
  "const kept = new Set(await readableCaseObjectIds(gate, db, 'docLink', userId, asked));",
  'await assertCaseAccessLimit(gate, db, userId, cases.map((nCaseid) => ({ nCaseid })), undefined, false, OWN_WORK_LIMIT);',
  // Task 30 fix round 1 (C1): OWN_WORK_LIMIT lets revoked pass only inside these own-work helpers.
  'const OWN_WORK_LIMIT = { revokedPasses: true } as const;',
  // Task 26 (C1): the generic team rule (teamCaseObjectIds, reads; assertCanChangeCaseObjectsAsTeam, writes).
  'const verdict = await teamVerdict(db, kind, userId, asked, ownWork);',
  'await assertCaseAccessLimit(gate, db, userId, [...verdict.cases].map((nCaseid) => ({ nCaseid })), undefined, verdict.isAdmin, OWN_WORK_LIMIT);',
  'if (asked.some((id) => !verdict.kept.has(id))) throw refusal;',
];
const EMAIL_CONTROLLER = 'apps/coreapi/src/controllers/email/email/email.controller.ts';
// The e-mail routes' case is inside cPath (a bucket key): EmailController.allow() works it out and runs the limit itself.
// CommonModule mounts the controller in coreapi, download and export, so each app credits it.
const EMAIL_CHECKS: Record<string, [string, string]> = {
  'GET /email/getattechment': [EMAIL_CONTROLLER, 'assertCaseAccessLimit(this.gate'],
  'GET /email/getemailparse': [EMAIL_CONTROLLER, 'assertCaseAccessLimit(this.gate'],
};
// coreapi's /upload routes (SEC-U1): UploadController.allow() works the case out from the ids and runs the limit itself.
const UPLOAD_CONTROLLER = 'apps/coreapi/src/controllers/upload/upload.controller.ts';
const UPLOAD_ROUTE_CHECKS: Record<string, [string, string]> = Object.fromEntries([
  'GET /upload/bundle', 'GET /upload/casedetail', 'GET /upload/ocrdata', 'GET /upload/sectiondetail', 'GET /upload/uploaddetail',
  'GET /upload/uploadfilter', 'GET /upload/uploadsummary', 'POST /upload/checkduplicacy', 'POST /upload/clear-completed',
  'POST /upload/replacefile', 'POST /upload/uploadlog',
].map((route) => [route, [UPLOAD_CONTROLLER, 'assertCaseAccessLimit(this.gate'] as [string, string]]));
const EXPLICIT_CHECKS: Record<string, Record<string, [string, string, ...string[]]>> = {
  upload: {
    'GET /upload/status': [CHUNKS_SERVICE, 'assertUploadWithinLimit(this.gate'],
    'POST /upload/complete-upload': [CHUNKS_SERVICE, 'assertUploadWithinLimit(this.gate'],
    'GET /realtime-upload/status': [CHUNKS_SERVICE, 'assertUploadWithinLimit(this.gate'],
    'POST /realtime-upload/complete-upload': [CHUNKS_SERVICE, 'assertUploadWithinLimit(this.gate'],
    // Task 20: the request names upload jobs only; the service resolves each job's case, checks membership (all or
    // nothing) and then runs assertUploadWithinLimit (upload-access.ts assertCanUseUploadJobs). SEC-U1, as well:
    // assertUploadJobsAccess finds their cases (active accounts) and runs the limit. Both run.
    'POST /upload/set-upload-status': [CHUNKS_SERVICE, 'assertCanUseUploadJobs(this.db, this.gate', 'assertUploadJobsAccess(this.db, this.gate'],
    'POST /upload/upload-job': [CHUNKS_SERVICE, 'assertCanUseUploadJobs(this.db, this.gate', 'assertUploadJobsAccess(this.db, this.gate'],
    // D1 (2026-12-18): the case id arrives as a multipart field / query the interceptor does not read; the service checks
    // case access (assertUploadCaseAccess) and runs the limit itself before any read or write.
    'POST /upload/load-file-original': [LOAD_FILE_ORIGINAL_SERVICE, 'assertUploadWithinLimit(this.gate'],
    'GET /upload/load-file-original/list': [LOAD_FILE_ORIGINAL_SERVICE, 'assertUploadWithinLimit(this.gate'],
    'GET /upload/load-file-original/download': [LOAD_FILE_ORIGINAL_SERVICE, 'assertUploadWithinLimit(this.gate'],
    // 2026-12-17 routes (classified 'uncovered' on 12-18 until checked): each service runs assertUploadCaseAccess and
    // assertUploadWithinLimit before any read or write; the case id is in a body / query the interceptor does not read.
    'POST /upload/cancel-remaining': [UPLOAD_CANCEL_SERVICE, 'assertUploadWithinLimit(this.gate'],
    'POST /upload/load-file': [UPLOAD_LOAD_FILE_SERVICE, 'assertUploadWithinLimit(this.gate'],
    'GET /upload/load-file/results': [UPLOAD_LOAD_FILE_SERVICE, 'assertUploadWithinLimit(this.gate'],
  },
  // The interceptor cannot read this route's case (it is inside cPath, a file path): downloadFile works it out and
  // runs the helper itself.
  coreapi: {
    'GET /caseactivity/download': [CASEACTIVITY_SERVICE, 'assertCaseAccessLimit(this.gate'],
    // SEC-U1 (fix/rt-qa-2026-10-28): the e-mail and /upload routes' own allow(); the Task 19/20/31 entries below
    // override the routes both branches pin, with both branches' texts.
    ...EMAIL_CHECKS,
    ...UPLOAD_ROUTE_CHECKS,
    // Task 26 (class A, audit §4): ATTENTION_ACCESS already requires an active member or a platform admin; the service
    // then runs the access limit of the case. The attention routes read nCaseid from a Record query (no DTO, so the
    // static scan sees no key); draft-recovery carries the case as `caseId` in the body / the stored key.
    'GET /caseactivity/attention-summary': [CASEACTIVITY_SERVICE, 'await assertCaseAccessLimit(this.gate, this.db, query.nMasterid, [{ nCaseid: query.nCaseid }]);'],
    'GET /caseactivity/attention-documents': [CASEACTIVITY_SERVICE, 'await assertCaseAccessLimit(this.gate, this.db, query.nMasterid, [{ nCaseid: query.nCaseid }]);'],
    'POST /draft-recovery/keys': [DRAFT_RECOVERY_SERVICE, 'await this.assertWithinLimit(userId, source);', 'return assertCaseAccessLimit(this.gate, this.db, userId, [{ nCaseid: source.caseId }]);'],
    'GET /draft-recovery/keys/:draftId': [DRAFT_RECOVERY_SERVICE, 'await this.assertWithinLimit(userId, p);', 'return assertCaseAccessLimit(this.gate, this.db, userId, [{ nCaseid: source.caseId }]);'],
    // Same: the case is inside cPath (a storage key); the handler runs the download app's helper itself. In download
    // and export the same CommonModule handler is credited by LIMIT_HELPERS (HELPER_APPS).
    'GET /email/getemailparse': [EMAIL_CONTROLLER, 'assertKeyWithinLimit(this.gate', 'assertCaseAccessLimit(this.gate'],
    // Task 31 (review C2): getattechment ran no check; it now runs getemailparse's rule (download / export: LIMIT_HELPERS).
    // Behaviour: email.access.spec.ts "GET /email/getattechment". Both handlers carry the same three calls, so the
    // getattechment signature (it takes the admin answer only for them) is pinned as well.
    'GET /email/getattechment': [
      EMAIL_CONTROLLER,
      'async getattechment(@Query() query: EmailAttachment, @Req() req: unknown, @Res() res: Response, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {',
      "await this.allow('getattechment', query.cPath, req, isAdmin);",
      'await assertKeyWithinLimit(this.gate, this.db, nMasterid, cPath, isAdmin);',
      'assertCaseAccessLimit(this.gate',
    ],
    // Task 19: the request names the object only (a contact, an upload row, a document); the handler resolves its
    // case, checks membership and then runs assertCaseAccessLimit (case-object-change-gate.ts, weblink-create-gate.ts).
    'POST /contact/contactdelete': ['apps/coreapi/src/controllers/contact/contact.controller.ts', "assertCanChangeCaseObject(this.gate, this.db, 'contact'"],
    'POST /upload/replacefile': [UPLOAD_CONTROLLER, "assertCanChangeCaseObject(this.gate, this.db, 'uploadRow'", 'assertCaseAccessLimit(this.gate'],
    'POST /weblink/insertweb': ['apps/coreapi/src/controllers/weblink/weblink.controller.ts', 'assertCanAddWebLink(this.db, this.gate'],
    // Task 26 (C1 writes): deleteweb names the link only; the team rule (platform admin, active member, or the
    // session-assigned owner) and the access limit of its case run before et_web_delete. Before: uncovered.
    // Task 26 (C1 writes): a saved search belongs to a case; the team rule (platform admin, active member, or the
    // session-assigned owner) and the access limit of its case run before et_savedsearch_delete.
    'DELETE /bundles/saved-search': ['apps/coreapi/src/services/bundle/bundle-creation.service.ts', "await assertCanChangeCaseObjectsAsTeam(this.gate, this.db, 'savedSearch', body?.nMasterid, [body?.nSearchid], SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL, SAVED_SEARCH_DELETE_REFUSED);"],
    'POST /weblink/deleteweb': ['apps/coreapi/src/controllers/weblink/weblink.controller.ts', "await assertCanChangeCaseObjectsAsTeam(this.gate, this.db, 'webLink', body?.nMasterid, [body?.nWebid], WEBLINK_OWNER_SESSION_ASSIGNED_SQL, WEB_DELETE_REFUSED);"],
    // Task 20: reads that name objects only (documents, folders): the handler resolves every object's case, checks
    // membership (all or nothing) and then runs assertCaseAccessLimit (case-object-change-gate.ts assertCanReadCaseObjects).
    'GET /individual/tabinfo': ['apps/coreapi/src/controllers/individual/individual.controller.ts', 'assertCanReadCaseObjects(this.gate, this.db'],
    'GET /assign/file_metadata': ['apps/coreapi/src/controllers/assign/assign.controller.ts', 'assertCanReadCaseObjects(this.gate, this.db'],
    // Task 26 (C1): the assign routes name documents only (jBDids / jFiles) and touch the caller's own rows. Each
    // document needs a platform admin, an active member, or a caller assigned to a session of its case; then the limit
    // of those cases. Reads drop what fails (viewTask: own tasks only for assignment-kept documents); writes are all or
    // nothing before the SP. Before: uncovered.
    'GET /assign/viewcontact': [ASSIGN_CONTROLLER, 'const docs = await this.readableDocs(query);', ASSIGN_TEAM_READ],
    'GET /assign/viewtag': [ASSIGN_CONTROLLER, 'const docs = await this.readableDocs(query);', ASSIGN_TEAM_READ],
    'GET /assign/viewTask': [ASSIGN_CONTROLLER, 'const docs = await this.readableDocs(query);', ASSIGN_TEAM_READ, 'const owned = await this.ownedTasks(query?.nMasterid, rows.map((row) => row?.nTaskid));'],
    'POST /assign/assignContact': [ASSIGN_CONTROLLER, 'await this.assertCanChangeDocs(body?.nMasterid, jsonIdList(body?.jFiles) ?? [body?.jFiles]);', ASSIGN_TEAM_WRITE],
    'POST /assign/assigntag': [ASSIGN_CONTROLLER, 'await this.assertCanChangeDocs(body?.nMasterid, jsonIdList(body?.jFiles) ?? [body?.jFiles]);', ASSIGN_TEAM_WRITE],
    'POST /assign/unassigncontact': [ASSIGN_CONTROLLER, 'await this.assertCanChangeDocs(body?.nMasterid, idArray(body?.jBDids));', ASSIGN_TEAM_WRITE],
    'POST /assign/unassigntag': [ASSIGN_CONTROLLER, 'await this.assertCanChangeDocs(body?.nMasterid, idArray(body?.jBDids));', ASSIGN_TEAM_WRITE],
    'GET /export/getfiledata': ['apps/coreapi/src/controllers/export/export.controller.ts', 'assertCanReadCaseObjects(this.gate, this.db'],
    // Same, for an upload row, a contact and web links.
    'GET /upload/ocrdata': [UPLOAD_CONTROLLER, "assertCanReadCaseObjects(this.gate, this.db, body?.nMasterid, [{ kind: 'uploadRow'", 'assertCaseAccessLimit(this.gate'],
    'GET /contact/getcontactdetail': ['apps/coreapi/src/controllers/contact/contact.controller.ts', "assertCanReadCaseObjects(this.gate, this.db, query?.nMasterid, [{ kind: 'contact'"],
    'GET /weblink/getweblinklist': ['apps/coreapi/src/controllers/weblink/weblink.controller.ts', "assertCanReadCaseObjects(this.gate, this.db, query?.nMasterid, [{ kind: 'webLink'"],
    // 'D' and 'F' first run the neighbour's view rule; then every type ('D', 'F', 'W') resolves the object's case and
    // runs the read gate (platform admin or active member, then the limit) through one call whose kind comes from the
    // type map (Task 20 fix round 1, review I1 and M5: both texts are pinned, so dropping a type from the gate fails).
    // Fix round 2 (B1): 'F' alone has a third path, the session-assigned FACT owner, which runs the same limit
    // (assertCaseAccessLimit on the FACT's case) inside assertOwnFactBySessionAssignment: pinned too. Fix round 3 (B2)
    // moved that helper, unchanged, to @app/global/case-access case-object-team-read.ts (the FACT / DocLink detail reads
    // reuse it); its limit call is pinned there (CASE_OBJECT_TEAM_READ below) and in case-object-team-read.spec.ts.
    'GET /navigation/sharedusers': [
      'apps/coreapi/src/services/navigation/shared-users-gate.ts',
      'await assertCanReadCaseObjects(gate, db, nMasterid, [{ kind: SHARED_USERS_KIND[cType], ids: [id] }], refused);',
      "{ D: 'docLink', F: 'fact', W: 'webLink' }",
      "if (cType !== 'F' || !isObjectId(nMasterid) || !isCaseObjectRefusal(error, refused)) throw error;",
      'await assertOwnFactBySessionAssignment(db, gate, nMasterid, id, refused);',
    ],
    // Task 20 fix round 1 (review I1): coreapi binds CaseTeamDocLinkService to the shared DocLink routes; its docdetail
    // keeps the DocLinks of cases the caller is an active member of (or all, for a platform admin) and runs the limit
    // of those cases (readableCaseObjectIds). realtime-server's docdetail (the shared DocLinkService) is unchanged.
    'GET /doclink/docdetail': ['apps/coreapi/src/services/doclink/case-team-doclink.service.ts', "readableCaseObjectIds(this.gate, this.db(), 'docLink'"],
    // Task 26 (C1 writes): docdelete runs the case team (platform admin, active member, or the session-assigned owner)
    // and the access limit of the DocLink's case before the owner gate and the SP. Before: uncovered.
    'POST /doclink/docdelete': ['apps/coreapi/src/services/doclink/case-team-doclink.service.ts', DOCLINK_DELETE_TEAM],
    // Task 20 fix round 3 (B2): the single-FACT list reads run the fact view rule, then the case team
    // (assertCanReadFactAsTeam: platform admin, active member, or the session-assigned owner) and the access limit of
    // the FACT's case, before the SP. Already `resolved` by the interceptor (nFSid); pinned so the team rule stays.
    'GET /fact/factlinks': [COREAPI_FACT_SERVICE, ...COREAPI_FACT_TEAM_READ],
    'GET /fact/factcontact': [COREAPI_FACT_SERVICE, ...COREAPI_FACT_TEAM_READ],
    'GET /fact/factshared': [COREAPI_FACT_SERVICE, ...COREAPI_FACT_TEAM_READ],
    'GET /fact/facttask': [COREAPI_FACT_SERVICE, ...COREAPI_FACT_TEAM_READ],
    // Task 26 (C1 reads): the multi-FACT reads (jFSids) keep, after the view rule, only the FACTs the caller may read as
    // a platform admin, an active member or the session-assigned owner, and run the limit of those cases. Before: uncovered.
    'GET /fact/factdetail': [COREAPI_FACT_SERVICE, 'const readable = await this.teamReadableFactIds(query.nMasterid, visible);', COREAPI_FACT_TEAM_MULTI],
    'GET /fact/factissuelinks': [COREAPI_FACT_SERVICE, 'const readable = await this.teamReadableFactIds(query.nMasterid, visible);', COREAPI_FACT_TEAM_MULTI],
  },
  // Task 19: same, for a pagination job and a presentation schedule row. Task 21: stopping a pagination job is a Case
  // Admin action; its gate resolves the job's case the same way and runs the same access-limit check (still resolved).
  pagination: {
    'POST /paginationdata/stoppagination': ['apps/pagination/src/controllers/paginationdata/paginationdata.controller.ts', "assertCaseAdminOfCaseObject(this.gate, this.db, 'paginationTask'"],
  },
  presentation: {
    'DELETE /present/setup/scheduleDelete': ['apps/presentation/src/controllers/setup/setup.controller.ts', "assertCanChangeCaseObject(this.gate, this.db, 'presentSchedule'"],
  },
  // Task 23: the request names an export file only (t_<cTransid>_<owner>.pdf). The handler's helper resolves the
  // transcript's session and case from the server's own rows, runs the session rule, then the access limit of that case
  // and Export / Download (export-file-access.ts assertCallerCanDownloadExport; platform admins pass, as everywhere).
  'realtime-server': {
    'GET /transcript/exportfile': [
      'apps/realtime-server/src/services/export/export-file-access.ts',
      'if (!(await callerCanSeeSession(db, user, scope.nSesid))) throw refused();',
      'await assertCaseAccessLimit(gate, db, user.userId, [{ nCaseid: scope.nCaseid }], enforced, false);',
      'await assertExportAllowed(db, user.userId, { bAdmin: false, nCaseids: [scope.nCaseid] });',
    ],
    // Task 20 fix round 3 (B2): one FACT read by nFSid: the fact view rule, then the case team (assertCanReadFactAsTeam:
    // platform admin, active member, or the session-assigned owner) and the access limit of the FACT's case, before the
    // SP. Already `resolved` by the interceptor (nFSid); pinned so the team rule stays.
    'GET /fact/detail': [
      'apps/realtime-server/src/services/fact/fact.service.ts',
      'await assertCanReadFactAsTeam(this.gate, this.db, query.nMasterid, query.nFSid, FACT_NOT_VIEWABLE);',
    ],
    // Task 26 (C1 reads): the single-FACT list reads run the fact view rule, then the case team and the access limit
    // (callerCanReadFactAsTeam), before the SP. Already `resolved` by the interceptor (nFSid); pinned so the rule stays.
    'GET /fact/factcontact': [REALTIME_FACT_SERVICE, ...REALTIME_FACT_TEAM_LIST],
    'GET /fact/factshared': [REALTIME_FACT_SERVICE, ...REALTIME_FACT_TEAM_LIST],
    'GET /fact/facttask': [REALTIME_FACT_SERVICE, ...REALTIME_FACT_TEAM_LIST],
    // Task 26 (C1 reads): TranscriptModule binds CaseTeamFactsheetService to the factsheet routes (the box's edge-token
    // relays included); every read runs the case team and the access limit before the shared service. Already
    // `resolved` by the interceptor (nFSid); pinned so the rule stays.
    'GET /factsheet/detail': [REALTIME_CASE_TEAM_FACTSHEET, 'return this.afterTeam(caller, query, () => ({ ...FACTSHEET_NOT_VIEWABLE }), () => super.detail(caller, query));', REALTIME_FACTSHEET_TEAM],
    'GET /factsheet/permissions': [REALTIME_CASE_TEAM_FACTSHEET, 'return this.afterTeam(caller, query, () => ({ ...FACTSHEET_NOT_VIEWABLE }), () => super.permissions(caller, query));', REALTIME_FACTSHEET_TEAM],
    'GET /factsheet/shared': [REALTIME_CASE_TEAM_FACTSHEET, 'return this.afterTeam(caller, query, () => [], () => super.shared(caller, query));', REALTIME_FACTSHEET_TEAM],
    'GET /factsheet/issues': [REALTIME_CASE_TEAM_FACTSHEET, 'return this.afterTeam(caller, query, () => [], () => super.issues(caller, query));', REALTIME_FACTSHEET_TEAM],
    'GET /factsheet/contacts': [REALTIME_CASE_TEAM_FACTSHEET, 'return this.afterTeam(caller, query, () => [], () => super.contacts(caller, query));', REALTIME_FACTSHEET_TEAM],
    'GET /factsheet/tasks': [REALTIME_CASE_TEAM_FACTSHEET, 'return this.afterTeam(caller, query, () => [[], [], []], () => super.tasks(caller, query));', REALTIME_FACTSHEET_TEAM],
    'GET /factsheet/links': [REALTIME_CASE_TEAM_FACTSHEET, 'return this.afterTeam(caller, query, () => [], () => super.links(caller, query));', REALTIME_FACTSHEET_TEAM],
    'GET /factsheet/factannotation': [REALTIME_CASE_TEAM_FACTSHEET, 'return this.afterTeam(caller, query, () => [], () => super.annotation(caller, query));', REALTIME_FACTSHEET_TEAM],
    // Task 20 fix round 3 (B2): TranscriptModule binds CaseTeamDocLinkService to the shared DocLink routes; both reads
    // keep only the DocLinks the caller may read as a platform admin, an active member of the DocLink's case or its
    // session-assigned owner, and run the limit of those cases (teamReadableDocLinkIds). Before: uncovered (jDocids /
    // nDocid name no case for the interceptor). A docdetail the venue box relays with a person's edge token runs the
    // same helper (fix round 3b, I1: the earlier edge-online early return is gone).
    'GET /doclink/docdetail': [REALTIME_CASE_TEAM_DOCLINK, 'const readable = await this.readable(caller, asked);', REALTIME_DOCLINK_TEAM_READ],
    'GET /doclink/docshared': [REALTIME_CASE_TEAM_DOCLINK, 'const readable = await this.readable(caller, [query.nDocid]);', REALTIME_DOCLINK_TEAM_READ],
    // Task 26 (C1 writes): docdelete (also the box relay row doclink.delete, with the person's edge token) runs the
    // case team and the access limit before the owner gate and the SP. Before: uncovered.
    'POST /doclink/docdelete': [REALTIME_CASE_TEAM_DOCLINK, DOCLINK_DELETE_TEAM],
    // Task 20 fix round 3 (F3): one session by nSesid (et_realtime_sessiondata): the by-id session rule for the token user
    // (callerCanSeeSession: platform admin, session assignment or ACTIVE team row, the ended test included) before the
    // SP. Already `resolved` by the interceptor (nSesid); pinned so the session rule stays.
    'GET /session/activesession/detail': [
      'apps/realtime-server/src/services/session/session.service.ts',
      "if (!(await callerCanSeeSession(this.db, user, query?.nSesid))) return { msg: -1, value: 'Failed to fetch' };",
    ],
    // Task 26 (C1 writes): a quick-mark delete names marks only (nHid / jHids); FactService runs the case team (platform
    // admin, ACTIVE member of each mark's case, or its owner assigned to a session there) and the access limit, all or
    // nothing, before the owner gate and the SP. Before: uncovered.
    'POST /fact/deleteHighlights': [REALTIME_FACT_SERVICE, QUICK_MARK_EXISTING_CALL, QUICK_MARK_DELETE_TEAM, QUICK_MARK_DELETE_CALL],
    'DELETE /issue/deleteHighlights': [REALTIME_FACT_SERVICE, QUICK_MARK_EXISTING_CALL, QUICK_MARK_DELETE_TEAM, QUICK_MARK_DELETE_CALL],
    // Task 31 (review C2): deleteCategory names a claim only (nICid) and ran no check; the claim gate of updateCategory
    // (an active member of the claim's case or a platform admin, the access limit included) runs before the SP.
    'DELETE /issue/deleteCategory': [
      'apps/realtime-server/src/services/issue/issue.service.ts',
      "const nICid = objectIdOf(param?.nICid, 'A claim id is required');",
      "await assertCallerCanChangeCaseObjects(this.db, caller, 'claim', [nICid], 'You are not permitted to change this claim');",
    ],
    'POST /issue/removemultihighlights': [
      'apps/realtime-server/src/services/issue/issue.service.ts',
      'if (jHids.length) await this.facts.assertCanDeleteQuickMarksAsTeam(caller, jHids);',
    ],
  },
  download: { ...EMAIL_CHECKS },
  export: { ...EMAIL_CHECKS },
};

/**
 * Hand-kept: routes that carry no case (sign-in, the caller's own profile, code tables, admin-only ...). Anything not
 * listed and not read as direct / resolved is uncovered. Each entry is an exact "METHOD /path" or a path prefix
 * ending in "*". Every entry must match at least one route of its app (a stale entry fails below).
 */
const NO_CASE: Record<string, string[]> = {
  coreapi: [
    'GET /', 'GET /team-data/timezone', 'GET /common/getcode', // hello, time zones, code table
    // help-centre content, not case data
    'GET /helpcenter/getcommontopics', 'GET /helpcenter/getfaqlist', 'GET /helpcenter/getkeywords', 'GET /helpcenter/getmodulelist', 'GET /helpcenter/getsubmodulelist', 'GET /helpcenter/module_detail', 'GET /helpcenter/sub_module_detail', 'POST /helpcenter/insertfeedback', 'POST /helpcenter/module_iu', 'POST /helpcenter/search_key', 'POST /helpcenter/sub_module_iu',
    'GET /user-dashboard/activity', 'GET /notifications/inbox', // lists across the caller's cases; their SQL drops ended cases itself
    'GET /permission/myadmin', // the cases the caller administers (2026-12-11a); et_my_admin_cases drops ended and archived cases itself
    // global role pages (Roles work): platform-wide role templates, no case named in the request
    'GET /permission/globalroles', 'POST /permission/globalrole', 'POST /permission/globalrole/template', 'GET /permission/globalrole/apply-preview', 'POST /permission/globalrole/apply',
    'GET /permission/catalogue', 'GET /permission/globalrole/detail', 'GET /permission/globalroles/coverage', 'POST /permission/globalrole/save', // role catalogue and role save (role creation flow)
    // OCR (2026-12-16): pauses or resumes ALL OCR, platform-wide; super admin only (OcrService.pauseAll refuses anyone
    // else with 403), names no case. Owner approved this classification on 2026-12-16.
    'POST /ocr/pause-all',
  ],
  'realtime-server': [
    'GET /', // venue-box enrolment and box admin: no case
    'GET /edge/admin/assignments', 'GET /edge/admin/events', 'GET /edge/admin/get', 'GET /edge/admin/list', 'GET /edge/admin/orphans', 'GET /edge/admin/shrink', 'GET /edge/admin/status', 'GET /edge/v1/challenge', 'POST /edge/admin/cases', 'POST /edge/admin/confirm-key', 'POST /edge/admin/create', 'POST /edge/admin/enroll-code', 'POST /edge/admin/quarantine', 'POST /edge/admin/resolve', 'POST /edge/admin/revoke', 'POST /edge/admin/shrink', 'POST /edge/v1/archive-url', 'POST /edge/v1/cert', 'POST /edge/v1/enroll',
    'GET /issue/dynamiccombo', 'GET /session/servers', 'GET /session/todayservers', // code table, server list
    'GET /transcript/download', // global admins only: the exports/ .docx it serves (<epoch>.docx) names no case
  ],
  presentation: ['GET /', 'GET /present/turn/config', 'GET /present/test'],
  downloadapi: ['GET /report'],
  sfu: ['GET /', 'GET /stats'], // hello and media-worker load numbers
  download: ['GET /download/ticket'], // a ticket only lets the caller call GET /download, which is checked
  export: ['GET /download/ticket'],
  upload: [
    'GET /', 'POST /profile/upload-image', 'POST /helpcenter/upload-image', 'POST /helpcenter/upload-image-ticket', // the caller's own image
    // D2 dry run (2026-12-18): the cleaner's latest report on the server's temporary upload parts, platform-wide; super
    // admin only (UploadCleanerController refuses anyone else with 403), names no case in the request.
    'GET /upload/cleaner/report',
  ],
};

const BODY_QUERY = [RouteParamtypes.BODY, RouteParamtypes.QUERY];

/** Property names a DTO class declares with a class-validator or @nestjs/swagger decorator (inherited ones included). */
export function declaredKeys(cls: unknown): string[] {
  if (typeof cls !== 'function' || cls === Object || cls === String || cls === Number || cls === Boolean || cls === Array) return [];
  const keys = new Set<string>();
  const storage = getMetadataStorage();
  for (const meta of storage.getTargetValidationMetadatas(cls as any, undefined as any, false, false)) keys.add(meta.propertyName);
  const swagger = Reflect.getMetadata('swagger/apiModelPropertiesArray', (cls as any).prototype) as string[] | undefined;
  for (const entry of swagger ?? []) keys.add(String(entry).replace(/^:/, ''));
  return [...keys];
}

/** Request keys a handler's @Body() / @Query() reads: the named key, or the DTO class's declared properties. */
export function requestKeysOf(controller: Function, handler: string): string[] {
  const args = (Reflect.getMetadata(ROUTE_ARGS_METADATA, controller, handler) ?? {}) as Record<string, { index: number; data?: unknown }>;
  const types = (Reflect.getMetadata('design:paramtypes', controller.prototype, handler) ?? []) as unknown[];
  const keys = new Set<string>();
  for (const [slot, arg] of Object.entries(args)) {
    if (!BODY_QUERY.includes(Number(slot.split(':')[0]))) continue;
    if (typeof arg.data === 'string' && arg.data) keys.add(arg.data);
    else for (const key of declaredKeys(types[arg.index])) keys.add(key);
  }
  return [...keys];
}

/** direct / resolved by what the request keys name; null when no key names a case. */
export function classifyKeys(keys: readonly string[]): 'direct' | 'resolved' | null {
  const known = keys.filter(k => Object.prototype.hasOwnProperty.call(CASE_REF_KEYS, k));
  if (known.some(k => CASE_REF_KEYS[k] === 'case')) return 'direct';
  return known.length ? 'resolved' : null;
}

function noCase(app: string, route: string): boolean {
  return (NO_CASE[app] ?? []).some(entry => (entry.endsWith('*') ? route.startsWith(entry.slice(0, -1)) : route === entry));
}

function classifyRoute(app: string, route: string, controller: Function, handler: string): Coverage {
  const [, routePath] = route.split(' ');
  // 1. an explicit helper in the handler, or in the service it hands to (EXPLICIT_CHECKS, in any app)
  if (HELPER_APPS.has(app)) {
    const source = String((controller.prototype as any)[handler]);
    if (LIMIT_HELPERS.some(name => new RegExp(name.startsWith('assert') && !name.includes('(') ? `\\b${name}\\b` : name).test(source))) return 'resolved';
  }
  if (EXPLICIT_CHECKS[app]?.[route]) return 'resolved';
  // 2. the interceptor (JWT callers: sign-in middleware stamps etCaller)
  if (INTERCEPTED.has(app)) {
    if (isCaseAccessExempt(routePath)) return 'none';
    const kind = classifyKeys(requestKeysOf(controller, handler));
    if (kind) return kind;
  }
  return noCase(app, route) ? 'none' : 'uncovered';
}

export function buildCoverage(): CoverageFile {
  const out: CoverageFile = {};
  for (const [app, module] of Object.entries(APPS)) {
    const rows: Record<string, Coverage> = {};
    for (const { route, controller, handler } of collectRouteHandlers(module)) {
      const next = classifyRoute(app, route, controller, handler);
      const prior = rows[route];
      // The same route served twice (two handlers): it is only as covered as the weakest.
      rows[route] = prior === 'uncovered' || next === 'uncovered' ? 'uncovered' : prior ?? next;
    }
    out[app] = Object.fromEntries(Object.entries(rows).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
  }
  return out;
}

describe('case access coverage: classification rules', () => {
  const { IsString, IsOptional } = require('class-validator');
  class ByCase { @IsString() nCaseid!: string; }
  class ByCases { @IsOptional() jCaseids?: string; }
  class ByDoc { @IsString() nBundledetailid!: string; }
  class ByNothing { @IsString() cName!: string; }
  class Bare { nCaseid!: string; }
  class Inherit extends ByDoc { @IsString() cOther!: string; }

  const { Body, Controller, Get, Post, Query } = require('@nestjs/common');
  @Controller('x')
  class Fixture {
    @Get('a') a(@Query() _q: ByCase) { return 1; }
    @Post('b') b(@Body() _b: ByCases) { return 1; }
    @Post('c') c(@Body() _b: ByDoc) { return 1; }
    @Post('d') d(@Body() _b: ByNothing) { return 1; }
    @Post('e') e(@Body() _b: Bare) { return 1; }
    @Post('f') f(@Body('nCaseid') _id: string) { return 1; }
    @Post('g') g(@Body() _b: any) { return 1; }
    @Post('h') h(@Body() _b: Inherit) { return 1; }
  }
  const kind = (handler: string) => classifyKeys(requestKeysOf(Fixture, handler));

  it('reads direct, resolved and no key from the DTO a route takes', () => {
    expect(kind('a')).toBe('direct');
    expect(kind('b')).toBe('direct');
    expect(kind('c')).toBe('resolved');
    expect(kind('d')).toBeNull();
    expect(kind('f')).toBe('direct');
    expect(kind('h')).toBe('resolved');
  });

  it('a DTO with bare properties, or any, is not seen (the blind spot is uncovered, never direct)', () => {
    expect(kind('e')).toBeNull();
    expect(kind('g')).toBeNull();
  });
});

describe('case access coverage: committed classification', () => {
  const computed = buildCoverage();

  it('matches case-access-coverage.json', () => {
    if (process.env['CASE_ACCESS_COVERAGE_WRITE'] === '1') {
      fs.writeFileSync(JSON_PATH, JSON.stringify(computed, null, 2) + '\n');
    }
    if (!fs.existsSync(JSON_PATH)) throw new Error(`no ${JSON_PATH}; run once with CASE_ACCESS_COVERAGE_WRITE=1 and commit it`);
    const committed = JSON.parse(fs.readFileSync(JSON_PATH, 'utf8')) as CoverageFile;
    expect(computed).toEqual(committed);
  });

  it('a route that is uncovered is in the committed known-uncovered list (a new route cannot slip in unclassified)', () => {
    const committed = JSON.parse(fs.readFileSync(JSON_PATH, 'utf8')) as CoverageFile;
    const fresh: string[] = [];
    for (const [app, rows] of Object.entries(computed)) {
      for (const [route, kind] of Object.entries(rows)) {
        if (kind === 'uncovered' && committed[app]?.[route] !== 'uncovered') fresh.push(`${app}: ${route}`);
      }
    }
    expect(fresh).toEqual([]);
  });

  it('every hand-kept no-case entry matches a route of its app', () => {
    for (const [app, entries] of Object.entries(NO_CASE)) {
      const routes = Object.keys(computed[app] ?? {});
      for (const entry of entries) {
        const hit = routes.some(route => (entry.endsWith('*') ? route.startsWith(entry.slice(0, -1)) : route === entry));
        expect({ app, entry, hit }).toEqual({ app, entry, hit: true });
      }
    }
  });

  it('every explicit check still contains its call', () => {
    for (const [app, rows] of Object.entries(EXPLICIT_CHECKS)) {
      for (const [route, [file, ...texts]] of Object.entries(rows)) {
        expect(computed[app]?.[route]).toBeDefined();
        const source = fs.readFileSync(path.join(REPO, file), 'utf8');
        for (const text of texts) expect({ app, route, text, found: source.includes(text) }).toEqual({ app, route, text, found: true });
      }
    }
  });

  it('every explicit check is credited: its route is classed resolved, in whichever app it is', () => {
    for (const [app, rows] of Object.entries(EXPLICIT_CHECKS)) {
      for (const route of Object.keys(rows)) {
        expect({ app, route, kind: computed[app]?.[route] }).toEqual({ app, route, kind: 'resolved' });
      }
    }
  });

  it('classifies every app of the access-limit wiring', () => {
    expect(Object.keys(computed).sort()).toEqual([...new Set([...INTERCEPTED, ...HELPER_APPS])].sort());
  });

  it('the shared team-read helpers keep the case check and the access limit in every branch (Task 20 fix round 3, B2)', () => {
    const source = fs.readFileSync(path.join(REPO, CASE_OBJECT_TEAM_READ), 'utf8');
    for (const text of CASE_OBJECT_TEAM_READ_LIMITS) expect({ text, found: source.includes(text) }).toEqual({ text, found: true });
  });
});

/*
 * Task 31 (review C2): a person with no active team row in a case is refused by the gate (verdict no_access) on every
 * route where it sees a case key. PHASE_A_NO_CHECK is the phase-A inventory (task-31-report.md section 3): 201 routes
 * that ran no membership test before. Each must now reach the gate (direct / resolved) or an explicit check.
 * The routes where a realtime session assignment still lets a person without an active row through are pinned per
 * scope ('session': the named session, B1 + SESSION_ACCESS_SQL; 'case': the caller's own rows, B2 own work).
 */
const PHASE_A_NO_CHECK: Record<string, string[]> = {
  'realtime-server': ['DELETE /issue/deleteCategory', 'GET /bundles/bundledetail', 'GET /bundles/bundledetail-search', 'GET /bundles/filedata', 'GET /bundles/folder-search', 'GET /bundles/index', 'GET /bundles/sections', 'GET /bundles/usersections', 'GET /feed/annotations', 'GET /issue/GetHighlightList', 'GET /issue/all/facts/list', 'GET /issue/detail', 'GET /issue/getIssueAnnotationList', 'GET /issue/getIssueCategorylist', 'GET /issue/getIssueDetailByIssueId', 'GET /issue/issuedetail/annotations', 'GET /issue/issuelist', 'GET /issue/issuelist_V2', 'GET /issue/navigate/checkdata', 'GET /issue/qfacts/list', 'GET /issue/qmarks/list', 'GET /marknav/all', 'GET /marknav/doclinks', 'GET /marknav/factbycompany', 'GET /marknav/factcompanylist', 'GET /marknav/factlinklist', 'GET /marknav/factlist', 'GET /marknav/marknavteamusers', 'GET /marknav/quickmarklist', 'GET /session/SessionDataV2', 'GET /session/activesession', 'GET /session/getassigned', 'GET /session/getlivesessionbycaseid', 'GET /session/searchusers', 'GET /session/sessiondata', 'GET /session/teamsusers', 'POST /bundles/bundle', 'POST /case-tuple/updates', 'POST /issue/getIssueAnnot', 'POST /issue/getannotationofpages', 'POST /issue/qfact/claim/sequence', 'POST /issue/qfact/sequence', 'POST /issue/setdefault', 'POST /issue/updateHighlightIssueIds'],
  'export': ['GET /common/getannotations', 'GET /common/getissuelist', 'GET /email/getattechment'],
  'download': ['GET /common/getannotations', 'GET /common/getissuelist', 'GET /email/getattechment'],
  'coreapi': ['GET /assign/checkassignbundleexists', 'GET /assign/viewcustombundle', 'GET /bundles/bundle_links', 'GET /bundles/bundledetail', 'GET /bundles/bundledetail-search', 'GET /bundles/bundlepermissions', 'GET /bundles/bundletab', 'GET /bundles/bundletag', 'GET /bundles/bundletypes', 'GET /bundles/checkissuetag', 'GET /bundles/download_selected_files', 'GET /bundles/download_update_serial', 'GET /bundles/file_links', 'GET /bundles/filedata', 'GET /bundles/folder-search', 'GET /bundles/getBundleparentids', 'GET /bundles/get_fileids', 'GET /bundles/get_filetypes', 'GET /bundles/getbundleshared', 'GET /bundles/getbundlesharedusers', 'GET /bundles/getdisplaycontact', 'GET /bundles/getdisplayfiles', 'GET /bundles/getdisplayissue', 'GET /bundles/getdisplaytag', 'GET /bundles/getoutgoingshared', 'GET /bundles/getshareduserby_bundleid', 'GET /bundles/index', 'GET /bundles/locationshare/users', 'GET /bundles/paginationdata', 'GET /bundles/searched-bundles', 'GET /bundles/sections', 'GET /bundles/teamsusers', 'GET /bundles/uploadsections', 'GET /bundles/usersections', 'GET /case/caseinfo', 'GET /caseactivity/downlaodscan_paginate', 'GET /caseactivity/getBundledata', 'GET /caseactivity/getBundlesizes', 'GET /caseactivity/getConnections', 'GET /caseactivity/getScandata', 'GET /caseactivity/getStoragedata', 'GET /caseactivity/getsessionls', 'GET /caseactivity/getuserlog', 'GET /caseactivity/getuserls', 'GET /caseactivity/scan_paginate', 'GET /common/getannotations', 'GET /common/getissuelist', 'GET /contact/contactfiles', 'GET /contact/getcompanylist', 'GET /contact/getcontact/caseroles', 'GET /contact/getcontact/companylist', 'GET /contact/getcontactlist', 'GET /contact/getcontactrole', 'GET /contact/mentiontag/exists', 'GET /email/getattechment', 'GET /individual/gethyperlinkfile', 'GET /individual/gettab', 'GET /individual/globannots', 'GET /individual/incomming/doclinks', 'GET /individual/incomming/factlinks', 'GET /individual/locationshare/sharedusers', 'GET /individual/outgoing/doclinks', 'GET /individual/outgoing/factlinks', 'GET /individual/toolbar/data', 'GET /marknav/all', 'GET /marknav/doclinks', 'GET /marknav/factbycompany', 'GET /marknav/factcompanylist', 'GET /marknav/factlinklist', 'GET /marknav/factlist', 'GET /marknav/quickmarklist', 'GET /navigation/all', 'GET /navigation/alllinks/list', 'GET /navigation/checknavigationdata', 'GET /navigation/doclinks', 'GET /navigation/factbycompany', 'GET /navigation/factcompanylist', 'GET /navigation/factlinklist', 'GET /navigation/factlist', 'GET /navigation/facttasks', 'GET /navigation/filetasks', 'GET /navigation/filter/destination', 'GET /navigation/filter/docinfo', 'GET /navigation/filter/incomming', 'GET /navigation/filter/outgoing', 'GET /navigation/filter/webinfo', 'GET /navigation/weblinks', 'GET /permission/permissionlist', 'GET /sidenav/contact/filecontacts', 'GET /sidenav/facts/issues', 'GET /sidenav/file/tasks', 'GET /sidenav/filetask/files', 'GET /sidenav/tasksbyissue', 'GET /team-data/assignedusers', 'GET /team-data/getuserdetail', 'GET /team-data/rolelist', 'GET /team-data/teamcolor', 'GET /team-data/teamcombo', 'GET /team-data/userlist', 'GET /upload/bundle', 'GET /upload/casedetail', 'GET /upload/sectiondetail', 'GET /upload/uploaddetail', 'GET /upload/uploadfilter', 'GET /upload/uploadsummary', 'GET /weblink/getwebData', 'GET /workspace/contacts', 'GET /workspace/doclinks/list', 'GET /workspace/facts/files', 'GET /workspace/facts/issues', 'GET /workspace/facts/list', 'GET /workspace/issues', 'GET /workspace/organize', 'GET /workspace/participants/companies', 'GET /workspace/participants/factlinks', 'GET /workspace/participants/list', 'GET /workspace/tasks/list', 'GET /workspace/tasks/users', 'POST /assign/bundlesassignment', 'POST /assign/bundlesunassignment', 'POST /assign/custombundlesassignment', 'POST /bundles-creations/bundlebuilder', 'POST /bundles-creations/copybundles', 'POST /bundles-creations/cutbundles', 'POST /bundles-creations/deletebundles', 'POST /bundles-creations/renamefile', 'POST /bundles-creations/sectionbuilder', 'POST /bundles-creations/setpermission', 'POST /bundles-creations/undobundles', 'POST /bundles-creations/updatebundledetail', 'POST /bundles-creations/updatetab', 'POST /bundles-creations/updatetag', 'POST /bundles/bundle', 'POST /case/casebuilder', 'POST /contact/case/contactbuilder', 'POST /contact/casecontact/rolebuilder', 'POST /contact/companybuilder', 'POST /contact/contactbuilder', 'POST /contact/contactrolebuilder', 'POST /fact/factdelete', 'POST /individual/updaterotation', 'POST /individual/updatesharelink', 'POST /upload/checkduplicacy', 'POST /workspace/tasks/factlink'],
  'indexapi': ['POST /generateindex/indexdata'],
};

const SESSION_SCOPE: Record<string, string[]> = {
  coreapi: ['GET /marknav/all', 'GET /marknav/quickmarklist'],
  'realtime-server': [
    'GET /feed/annotations',
    'GET /issue/GetHighlightList', 'GET /issue/all/facts/list', 'GET /issue/detail', 'GET /issue/getIssueAnnotationList',
    'GET /issue/getIssueDetailByIssueId', 'GET /issue/issuedetail/annotations', 'GET /issue/issuelist', 'GET /issue/issuelist_V2',
    'GET /issue/navigate/checkdata', 'GET /issue/qfacts/list', 'GET /issue/qmarks/list',
    'GET /marknav/all', 'GET /marknav/doclinks', 'GET /marknav/factbycompany', 'GET /marknav/factcompanylist',
    'GET /marknav/factlinklist', 'GET /marknav/factlist', 'GET /marknav/marknavteamusers', 'GET /marknav/quickmarklist',
    'POST /fact/insertfact', 'POST /fact/insertquickfact', // Task 31 fix round 2, fix1-M1: the assignee's own unshared FACT
    'GET /fact/livecapture-context', 'POST /fact/captureline', // Task 31 fix round 2, fix1-M1: Quick Mark QFACT on the RT page
    'GET /session/SessionDataV2', 'GET /session/getassigned', 'GET /session/sessiondata',
    'POST /issue/getIssueAnnot', 'POST /issue/getannotationofpages', 'POST /issue/setdefault', 'POST /issue/updateHighlightIssueIds',
  ],
};

const CASE_SCOPE: Record<string, string[]> = {
  coreapi: [
    'DELETE /comments/delete', 'GET /bundles/recentFile', 'GET /case/caseinfo', 'GET /bundles/saved-search', 'GET /case/notifications', 'GET /case/syncnotifications',
    'GET /comments/grid', 'GET /comments/users', 'GET /export/getexportdata',
    'GET /tag/taglist', 'GET /task/gettask', 'GET /task/gettaskdetail', 'GET /task/gettaskdetail/v2', 'GET /team-setup/highlight-prefs',
    'GET /team-setup/uimode', 'GET /ticket/tickets', 'GET /workspace/private-groups', 'GET /workspace/views',
    'POST /assign/assigntask', 'POST /assign/unassigntask', 'POST /bundles-creations/clearrecent', 'POST /bundles-creations/insert/recent',
    'POST /bundles/saved-search', 'POST /case/notification/delete', 'POST /comments/add', 'POST /export/clearall', 'POST /export/deleteexport',
    'POST /fact/addhighlight', 'POST /fact/convertfact', 'POST /fact/deletehighlight', 'POST /fact/factupdate', 'POST /fact/quickfactupdate',
    'POST /fact/update/factnote', 'POST /sidenav/task/status/update', 'POST /tag/tagBuilder', 'POST /task/facttaskdelete',
    'POST /task/taskBuilder/updatestatus', 'POST /task/taskdelete', 'POST /task/updateTask', 'POST /task/updateTaskProgress',
    'POST /team-setup/highlight-prefs', 'POST /team-setup/uimode', 'POST /ticket/clearticket', 'POST /ticket/ticketbuilder',
    'POST /upload/clear-completed', 'POST /upload/uploadlog', 'POST /workspace/private-groups', 'POST /workspace/views', 'PUT /comments/edit',
  ],
  'realtime-server': [
    'DELETE /marknav/history/delete', 'GET /comments/grid', 'GET /marknav/history/exist', 'GET /marknav/needs-review',
    'GET /session/getlivesessionbycaseid', 'GET /team-setup/uimode', 'POST /comments/add', 'POST /fact/quickfactupdate', 'POST /issue/qfact/claim/sequence', 'POST /issue/qfact/sequence',
    'POST /factsheet/delete', 'POST /factsheet/save', 'POST /factsheet/unshare', 'POST /marknav/history/insert', 'POST /marknav/place',
    'POST /team-setup/uimode',
  ],
  export: ['GET /data/list', 'POST /data/delete'],
};

describe('case access membership (Task 31, review C2)', () => {
  const computed = buildCoverage();

  it('every phase-A no-check route now reaches the gate or an explicit check (direct or resolved)', () => {
    const open: string[] = [];
    let count = 0;
    for (const [app, routes] of Object.entries(PHASE_A_NO_CHECK)) {
      for (const route of routes) {
        count++;
        const kind = computed[app]?.[route];
        if (kind !== 'direct' && kind !== 'resolved') open.push(`${app}: ${route} (${kind})`);
      }
    }
    // 201 in the phase-A inventory, less the 6 batch/* rows removed with the legacy batch-file service (2026-12-14).
    expect(count).toBe(195);
    expect(open).toEqual([]);
  });

  /** { app: { route: scope } } for every handler carrying @CaseAccessSessionRoute (a route served twice: every handler). */
  function scopes(): Record<string, Record<string, string[]>> {
    const out: Record<string, Record<string, string[]>> = {};
    for (const [app, module] of Object.entries(APPS)) {
      for (const { route, controller, handler } of collectRouteHandlers(module)) {
        const meta = caseAccessSessionRouteOf((controller.prototype as any)[handler]);
        if (!meta) continue;
        ((out[meta.scope] ??= {})[app] ??= []).push(route);
      }
    }
    for (const byApp of Object.values(out)) for (const app of Object.keys(byApp)) byApp[app] = [...new Set(byApp[app])].sort();
    return out;
  }
  const sorted = (m: Record<string, string[]>) => Object.fromEntries(Object.entries(m).map(([a, r]) => [a, [...r].sort()]));

  it("the 'session' scope is exactly the pinned list", () => {
    expect(scopes()['session'] ?? {}).toEqual(sorted(SESSION_SCOPE));
  });

  it("the 'case' scope is exactly the pinned list", () => {
    expect(scopes()['case'] ?? {}).toEqual(sorted(CASE_SCOPE));
  });

  it("every 'session' route names a session in its request (otherwise the scope could never let anyone through)", () => {
    const missing: string[] = [];
    for (const [app, module] of Object.entries(APPS)) {
      for (const { route, controller, handler } of collectRouteHandlers(module)) {
        if (caseAccessSessionRouteOf((controller.prototype as any)[handler])?.scope !== 'session') continue;
        const keys = requestKeysOf(controller, handler);
        if (!keys.some((k) => CASE_REF_KEYS[k] === 'session')) missing.push(`${app}: ${route}`);
      }
    }
    expect(missing).toEqual([]);
  });

  it('no handler is on both the assignment allow-list and a session scope', () => {
    const both: string[] = [];
    for (const [app, module] of Object.entries(APPS)) {
      for (const { route, controller, handler } of collectRouteHandlers(module)) {
        const fn = (controller.prototype as any)[handler];
        if (caseAccessSessionRouteOf(fn) && caseAccessAssignmentRouteOf(fn)) both.push(`${app}: ${route}`);
      }
    }
    expect(both).toEqual([]);
  });
});
