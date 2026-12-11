import { DbService } from '@app/global/db/pg/db.service';
import { ForbiddenException, Injectable, InternalServerErrorException, Logger } from '@nestjs/common';
import { isRefusedUnassignedYellowChange, isReservedUnassignedColor, RESERVED_UNASSIGNED_COLOR_MESSAGE } from '@app/api-kernel';
import { FactService } from '../fact/fact.service';
import { assertCanDeleteQuickMark } from '../session/quick-mark-gate';
import { SessionListReq } from '../../interfaces/session.interface';
import {
  CheckNavigatedata,
  DeleteIssueCategoryParam,
  DeleteIssueDetailParam,
  GetAllFactList,
  GetIssueDetailsGroupedParam,
  GetIssueDetailsParam,
  GetQfactList,
  GetQmarkList,
  HighlightListParam,
  InsertHighlightsRequestBody,
  InsertIssueDetailRequestBody,
  IssueCategoryRequestBody,
  IssueListParam,
  IssueRequestBody,
  UpdateIssueDetailRequestBody,
  annotationsReq,
  catListParam,
  defaultSetupReq,
  deleteHighlightsRequestBody,
  deleteIssueRequestBody,
  getAnnotHighlightEEP,
  getIssueAnnotationListBody,
  getLastIssueMDL,
  isseDetailByIdBody,
  issuedetaillist_by_issueidBody,
  removeMultipleHighlightsReq,
  updateDetailIssueNote,
  updateHighlightIssueIdsReq,
  IssueByidParam,
  issueSequenceParam,
  claimSequenceParam,
  qfactSequenceParam,
  qfactClaimSequenceParam,
  deleteClaimRequestBody,
  UpdateClaimRequestBody,
} from '../../interfaces/issue.interface';
import { ExportService } from '../export/export.service';
import { schemaType } from '@app/global/interfaces/db.interface';
import {
  assertCallerCanAddIssueDetail, assertCallerCanChangeIssueDetail, assertCallerCanReadIssueDetail, assertCallerCanSeeSessions,
  assertIssueDetailStaysPut, markPlaceOf,
} from '../session/session-access-gate';
import { assertCallerCanChangeCaseObjects, assertIssuesOfCase, markIssueIdsOf, objectIdOf, objectIdsOf } from './issue-change-gate';
import { assertCanAddQuickMark } from '../session/quick-mark-gate';
import type { RealtimeUser } from '../../middleware/realtime-auth.middleware';
// import { IssueFgaService } from '../issue-fga/issue-fga.service';

/**
 * The issue / claim / highlight write SPs check ownership against the acting user, so the id they
 * read must be the JWT user (RealtimeAuthMiddleware sets req.user; the controller passes it here as
 * `caller`). RealtimeAuthMiddleware only overwrites keys the client sent, and several DTOs carry no
 * user id at all, so each write below sets the caller key itself, spread LAST so a client-sent
 * nUserid / nMasterid can never win. The key goes into the SP parameter, never into the validated
 * DTO, so forbidNonWhitelisted is not involved. Without a caller nothing reaches the DB.
 */
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Task 31 fix round 2 (B): how many of the ids in $1 are marks of user $2 on session $3 (issue/updateHighlightIssueIds). */
export const HIGHLIGHT_IDS_OWNED_SQL = `SELECT count(DISTINCT h."nHid")::int AS n
  FROM "RHighlights" h
 WHERE h."nHid" = ANY($1::uuid[]) AND h."nUserid" = $2::uuid AND h."nSessionId" = $3::uuid`;

/**
 * Task 31 fix round 3 (out of scope 2): how many of the issue ids in $1 are issues of the case of session $2 (and of $3
 * when the request names a case), or case-less shared issues (the rule ISSUES_IN_CASE_SQL uses for Marks).
 */
export const DEF_ISSUES_IN_SESSION_CASE_SQL = `SELECT count(DISTINCT i."nIid")::int AS n
  FROM public."RIssueMaster" i
  JOIN "RSessionMaster" r ON r."nSesid" = $2::uuid AND ($3::uuid IS NULL OR r."nCaseid" = $3::uuid)
 WHERE i."nIid" = ANY($1::uuid[]) AND (i."nCaseid" = r."nCaseid" OR i."nCaseid" IS NULL)`;

function missingCaller() {
  return { msg: -1, value: 'A token is required for authentication', error: 'Missing user' };
}

const logger = new Logger('IssueService');
/** A failed SP's error (a message string or the driver's error object) as one log line; never sent to the client. */
function dbErrorText(error: any): string {
  if (typeof error === 'string') return error;
  const code = error?.code ? `${error.code} ` : '';
  return `${code}${error?.message ?? ''}${error?.where ? ` (${error.where})` : ''}`.trim() || 'unknown error';
}

@Injectable()
export class IssueService {
  realTimeSchema: schemaType = 'realtime';

  constructor(
    private db: DbService,
    private exportService: ExportService,
    // One quick-mark write path (7b / D8): the issue/* highlight routes delegate to FactService.
    private readonly facts: FactService,
    // private issueFga: IssueFgaService,
  ) { }

  async getIssueCategory(body: catListParam): Promise<any> {
    let res = await this.db.executeRef('realtime_issuecategory', body);
    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch', error: res.error };
    }
  }
  async getIssueList(body: IssueListParam): Promise<any> {
    // 1. get permissions
    // let jIssuePerms = await this.issueFga.getIssuePermissionsJson(body.nUserid, 'fully-consistent');
    // console.log('jIssuePerms', jIssuePerms);

    // // 2. send only IDs to DB
    // body['jIssueIds'] = jIssuePerms.map((p) => p.issueId);

    const res = await this.db.executeRef('realtime_issuelist', body);

    if (res.success) {
      // let allIssues = res.data[0];

      // Merge permissions with DB results using base permissions only
      // allIssues = allIssues.map((issue: any) => {
      //   const perms = jIssuePerms.find((p) => p.issueId === issue.nIid);
      //   return {
      //     ...issue,
      //     view: perms?.view ?? false,
      //     edit: perms?.edit ?? false,
      //     delete: perms?.delete ?? false,
      //   };
      // });

      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch issue list', error: res.error };
    }
  }

  

  

  // async deleteIssue(body: deleteIssueRequestBody): Promise<any> {
  //   const parameter = {
  //     ...body,
  //     cPermission: 'D',
  //   };
  //   const res = await this.db.executeRef('realtime_handle_issue_master', parameter);

  //   if (res.success) {
  //     return res.data[0];
  //   } else {
  //     return { msg: -1, value: 'Failed to handle issue', error: res.error };
  //   }
  // }
  async handleIssueCategory(
    body: IssueCategoryRequestBody,
    permission: 'I' | 'U',
    caller: string | undefined,
  ): Promise<any> {
    if (!caller) return missingCaller();
    // Task 19 fix round 1 (issue/updateCategory): 'U' overwrites cCategory / nUserid of whatever claim nICid names, so
    // the claim gate of updateClaimDetail runs first, before the stored colour is read.
    if (permission === 'U') {
      const nICid = objectIdOf(body?.nICid, 'A claim id is required');
      await assertCallerCanChangeCaseObjects(this.db, caller, 'claim', [nICid], 'You are not permitted to change this claim');
    }
    // The yellow kept for Unassigned (2026-11-06): an update may not change a claim's colour into it; a claim that
    // already has it keeps it. A create is refused on the body (NotUnassignedYellow).
    if (permission === 'U' && body.nICid && isReservedUnassignedColor(body.cColor)) {
      const read = await this.db.rowQuery('SELECT "cColor" FROM public."IssueCategory" WHERE "nICid" = $1::uuid', [body.nICid]);
      const stored = read?.success && Array.isArray(read.data) && read.data.length ? (read.data[0]?.cColor ?? null) : undefined;
      if (isRefusedUnassignedYellowChange(body.cColor, stored, body.cCategory)) {
        return { msg: -1, value: RESERVED_UNASSIGNED_COLOR_MESSAGE, error: 'reserved colour' };
      }
    }
    // The SP reads nUserid today; nMasterid carries the same caller for an acting-user check keyed on it.
    const parameter = { ...body, cICtype: permission, nUserid: caller, nMasterid: caller };
    const res = await this.db.executeRef(
      'realtime_handle_issue_category',
      parameter,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to handle issue category',
        error: res.error,
      };
    }
  }

  async deleteIssueCategory(param: DeleteIssueCategoryParam, caller: string | undefined): Promise<any> {
    if (!caller) return missingCaller();
    // Task 31 (review C2): deleteCategory ran no check at all; it now runs the claim gate of updateCategory first.
    const nICid = objectIdOf(param?.nICid, 'A claim id is required');
    await assertCallerCanChangeCaseObjects(this.db, caller, 'claim', [nICid], 'You are not permitted to change this claim');
    const parameter = { ...param, cICtype: 'D', nUserid: caller, nMasterid: caller };
    console.log('deleteIssueCategory', parameter);
    const res = await this.db.executeRef(
      'realtime_handle_issue_category',
      parameter,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to delete issue category',
        error: res.error,
      };
    }
  }

  async executeIssueDetailOperation<T>(
    body: T,
    permission: 'I' | 'U' | 'D',
    caller: string | undefined,
  ): Promise<any> {
    if (!caller) return missingCaller();
    // Task 19: 'D' deletes whatever RIssueDetail row nIDid names: its author (with a path to its case) or an admin only.
    if (permission === 'D') await assertCallerCanChangeIssueDetail(this.db, caller, (body as DeleteIssueDetailParam)?.nIDid);
    // Task 20 Addendum 12 / 13: 'I' inserts a mark with the body's nCaseid / nSessionid and links nLID / cIidStr. Both
    // places are required, the session must be a live one of that case and the caller on its team or assigned to it (or a
    // platform admin), and every linked issue an issue of that case. The 400s run before any look-up.
    if (permission === 'I') {
      const insert = body as InsertIssueDetailRequestBody;
      const place = markPlaceOf(insert);
      const issues = markIssueIdsOf(insert);
      await assertCallerCanAddIssueDetail(this.db, caller, place);
      await assertIssuesOfCase(this.db, caller, place.nCaseid, issues);
    }
    // Fix round 1: 'U' rewrites that row too, makes the caller its nUserid and sets its nCaseid / nSessionid from the
    // body: the same gate, and the mark stays in its own case and session. Task 20 Addendum 14: an absent nCaseid /
    // nSessionid would be written as NULL (the mark detached), so both are required (400 before any look-up); Addendum
    // 13: every linked issue is an issue of the mark's case.
    if (permission === 'U') {
      const update = body as UpdateIssueDetailRequestBody;
      const place = markPlaceOf(update);
      const issues = markIssueIdsOf(update);
      assertIssueDetailStaysPut(await assertCallerCanChangeIssueDetail(this.db, caller, update?.nIDid), update);
      await assertIssuesOfCase(this.db, caller, place.nCaseid, issues);
    }
    const parameter =
      permission === 'D'
        ? {
          nIDid: (body as DeleteIssueDetailParam).nIDid,
          nUserid: caller,
          cPermission: permission,
        }
        : { ...body, cPermission: permission, nUserid: caller };
    const res = await this.db.executeRef(
      'realtime_handle_issue_detail',
      parameter,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to handle issue detail',
        error: res.error,
      };
    }
  }

  /** issue/insertHighlights = fact/insertHighlights since 7b / D8: one write path, realtime.et_qmark_handler (complete body). */
  async insertHighlights(
    body: InsertHighlightsRequestBody,
    permission: 'I' | 'D',
    user: RealtimeUser | undefined,
  ): Promise<any> {
    if (!user?.userId) return missingCaller();
    return this.facts.insertHighlights(body, permission, user);
  }

  async removemultihighlights(body: removeMultipleHighlightsReq, user: RealtimeUser | undefined): Promise<any> {
    const caller = user?.userId;
    if (!caller) return missingCaller();
    // Task 26 (C1 writes): first the case team of every mark named (all or nothing; FactService's rule, shared with
    // fact/deleteHighlights). An empty list deletes nothing and asks nothing, as before.
    const jHids = Array.isArray(body?.jHids) ? body.jHids : [];
    if (jHids.length) await this.facts.assertCanDeleteQuickMarksAsTeam(caller, jHids);
    // 7b / D8: every quick mark named must be the caller's (or the caller a platform admin), as fact/deleteHighlights checks.
    for (const nHid of Array.isArray(body?.jHids) ? body.jHids : []) await assertCanDeleteQuickMark(this.db, user, nHid);
    const res = await this.db.executeRef(
      'realtime_delete_multiple_rhighlights',
      { ...body, nUserid: caller },
    );

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to handle issue highlights',
        error: res.error,
      };
    }
  }

  /** issue/deleteHighlights = fact/deleteHighlights since 7b / D8: the owner rule, then realtime.et_qmark_handler. */
  async deleteHighlights(body: any, permission: 'I' | 'D', user: RealtimeUser | undefined): Promise<any> {
    if (!user?.userId) return missingCaller();
    return this.facts.deleteHighlights({ ...body, nMasterid: user.userId }, 'D', user.isAdmin === true);
  }

  /** @deprecated the public-schema write path, no route reaches it since 7b / D8. */
  private async deleteHighlightsPublic(body: any, permission: 'I' | 'D', caller: string | undefined): Promise<any> {
    if (!caller) return missingCaller();
    const parameter = { ...body, permission: permission, nUserid: caller };
    const res = await this.db.executeRef(
      'realtime_handle_rhighlights',
      parameter,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to handle issue highlights',
        error: res.error,
      };
    }
  }
  async GetHighlightLists(body: HighlightListParam): Promise<any> {
    const res = await this.db.executeRef('realtime_get_highlightlist', body);

    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch issue list', error: res.error };
    }
  }

  /** One mark by id, for its author or a platform admin only (assertCallerCanReadIssueDetail): never the SP's "every mark" answer to no id. */
  async getIssueDetails(param: GetIssueDetailsParam, user: RealtimeUser | undefined): Promise<any> {
    await assertCallerCanReadIssueDetail(this.db, user, param?.nIDid);
    const res = await this.db.executeRef('realtime_get_issue_details', param);

    if (res.success) {
      return res.data[0];
    } else {
      // The SP's error (SQL / Postgres text) is logged here and never sent to the client.
      logger.error(`realtime_get_issue_details failed: ${dbErrorText(res.error)}`);
      return { msg: -1, value: 'Failed to fetch issue details' };
    }
  }

  async getIssueDetailsAnnot(param: GetIssueDetailsGroupedParam): Promise<any> {
    const res = await this.db.executeRef(`realtime_get_issue_annot`, param);
    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to fetch grouped issue details',
        error: res.error,
      };
    }
  }

  /*      async insertIssueDetail(body: InsertIssueDetailRequestBody): Promise<any> {
          const parameter = { ...body, cPermission: "I" };
          const res = await this.db.executeRef('realtime_handle_issue_detail', parameter);
      
          if (res.success) {
            return res.data[0];
          } else {
            return { msg: -1, value: 'Failed to handle issue detail', error: res.error };
          }
        }
  
        async updateIssueDetail(body: UpdateIssueDetailRequestBody): Promise<any> {
          const parameter = { ...body, cPermission: "U" };
          const res = await this.db.executeRef('realtime_handle_issue_detail', parameter);
      
          if (res.success) {
            return res.data[0];
          } else {
            return { msg: -1, value: 'Failed to handle issue detail', error: res.error };
          }
        }
      
        async deleteIssueDetail(param: DeleteIssueDetailParam): Promise<any> {
          const parameter = { nIDid: param.nIDid, cPermission: 'D' };
          const res = await this.db.executeRef('realtime_handle_issue_detail', parameter);
      
          if (res.success) {
            return res.data[0];
          } else {
            return { msg: -1, value: 'Failed to delete issue detail', error: res.error };
          }
        }*/

  async getIssueDetailby_issue_id(
    body: issuedetaillist_by_issueidBody,
  ): Promise<any> {
    const params = { ...body, ref: 2 };
    const res = await this.db.executeRef(
      'realtime_issuedetail_by_issueid',
      params,
    );

    if (res.success) {
      return res.data;
    } else {
      return {
        msg: -1,
        value: 'Failed to fetch getIssueDetailby_issue_id',
        error: res.error,
      };
    }
  }

  async getIssueAnnotationList(body: getIssueAnnotationListBody): Promise<any> {
    const res = await this.db.executeRef(
      'realtime_get_issue_annotation_list',
      body,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to fetch realtime_get_issue_annotation_list',
        error: res.error,
      };
    }
  }

  /** One mark by id, for its author or a platform admin only (assertCallerCanReadIssueDetail). */
  async getIssueDetailById(body: isseDetailByIdBody, user: RealtimeUser | undefined): Promise<any> {
    await assertCallerCanReadIssueDetail(this.db, user, body?.nIDid);
    const res = await this.db.executeRef(
      'realtime_get_issuedetail_by_id',
      body,
    );

    if (res.success) {
      return res.data[0];
    } else {
      // The SP's error (SQL / Postgres text) is logged here and never sent to the client, nor is the SP's name.
      logger.error(`realtime_get_issuedetail_by_id failed: ${dbErrorText(res.error)}`);
      return { msg: -1, value: 'Failed to fetch issue details' };
    }
  }

  async getAnnotationOfPages(body: getIssueAnnotationListBody): Promise<any> {
    body['ref'] = 2;
    console.log(
      '\n\n\n\n\n\n',
      'realtime_get_issue_annotation_highlight',
      '\n',
      body,
      '\n\n\n\n\n\n',
    );
    const res = await this.db.executeRef(
      'realtime_get_issue_annotation_highlight',
      body,
    );

    if (res.success) {
      return res.data;
    } else {
      return {
        msg: -1,
        value: 'Failed to fetch realtime_get_issue_annotation_highlight',
        error: res.error,
      };
    }
  }

  // getcCodeMaster (combo_codemaster) moved to @app/rt-features/code-tables CodeTableService (Phase 10).

  /**
   * Task 31 fix round 2 (B): et_realtime_update_default_h_issue rewrites RHighlightMapid and RHighlights."nLID" for every
   * id in jHids with no owner or session test, so before it runs every id must be the caller's own mark on the named
   * session (any caller; no admin bypass). Anything else (foreign, unknown, other session, malformed, no session, failed
   * look-up) is 403 and the SP is not called. An empty jHids (the preference path) needs no look-up.
   */
  private async assertOwnHighlightsOnSession(body: updateHighlightIssueIdsReq, caller: string): Promise<void> {
    const raw: unknown[] = Array.isArray(body?.jHids) ? body.jHids : [];
    if (!raw.length) return;
    const refuse = () => new ForbiddenException('A mark in this request is not yours on this session');
    if (!raw.every((id) => typeof id === 'string' && UUID_RE.test(id)) || typeof body?.nSessionid !== 'string' || !UUID_RE.test(body.nSessionid)) {
      throw refuse();
    }
    const ids = [...new Set((raw as string[]).map((id) => id.toLowerCase()))];
    const res = await this.db.rowQuery(HIGHLIGHT_IDS_OWNED_SQL, [ids, caller, body.nSessionid]);
    const owned = res?.success ? Number(res.data?.[0]?.n ?? 0) : -1;
    if (owned !== ids.length) throw refuse();
  }

  /**
   * Task 31 fix round 3 (out of scope 2): the SP stores cDefHIssues on the caller's session row and maps every jHids mark
   * to each nIid with no case test. Every nIid must be an issue of the named session's case (and of nCaseid when sent),
   * or a case-less shared issue: 403 otherwise, 500 when the look-up fails. An empty list asks nothing.
   * Task 31 fix round 4 (Low): the SP also writes nLID (the last-used issue) to the caller's marks and session row with
   * no case test, even when cDefHIssues is empty, so nLID goes into the same look-up under the same rule. An absent,
   * null or empty nLID (the SP's NULLIF) asks nothing; a non-uuid one is 403.
   */
  private async assertDefaultIssuesInCase(body: updateHighlightIssueIdsReq): Promise<void> {
    const raw: unknown[] = Array.isArray(body?.cDefHIssues) ? body.cDefHIssues : [];
    const nLID: unknown = body?.nLID;
    const hasLID = nLID !== undefined && nLID !== null && nLID !== '';
    if (!raw.length && !hasLID) return;
    const refuse = () => new ForbiddenException('An issue in this request is not an issue of this case');
    const ids: string[] = [];
    for (const item of raw) {
      const nIid = item && typeof item === 'object' ? (item as { nIid?: unknown }).nIid : undefined;
      if (typeof nIid !== 'string' || !UUID_RE.test(nIid)) throw refuse();
      ids.push(nIid.toLowerCase());
    }
    if (hasLID) {
      if (typeof nLID !== 'string' || !UUID_RE.test(nLID)) throw refuse();
      ids.push(nLID.toLowerCase());
    }
    if (typeof body?.nSessionid !== 'string' || !UUID_RE.test(body.nSessionid)) throw refuse();
    const named = typeof body?.nCaseid === 'string' && UUID_RE.test(body.nCaseid) ? body.nCaseid : null;
    const distinct = [...new Set(ids)];
    let res: any;
    try {
      res = await this.db.rowQuery(DEF_ISSUES_IN_SESSION_CASE_SQL, [distinct, body.nSessionid, named]);
    } catch (error) {
      res = { success: false, error };
    }
    if (!res?.success) {
      logger.error(`default issue look-up failed: ${res?.error?.message ?? res?.error}`);
      throw new InternalServerErrorException('Could not check the issues of this case');
    }
    if (Number(res.data?.[0]?.n ?? -1) !== distinct.length) throw refuse();
  }

  async updateHighlightIssueIds(
    body: updateHighlightIssueIdsReq,
    caller: string | undefined,
  ): Promise<any> {
    if (!caller) return missingCaller();
    await this.assertOwnHighlightsOnSession(body, caller);
    await this.assertDefaultIssuesInCase(body);
    const res = await this.db.executeRef(
      'realtime_update_default_h_issue',
      { ...body, nUserid: caller, nMasterid: caller },
    );

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to handle realtime_update_default_h_issue',
        error: res.error,
      };
    }
  }

  async FilterLastSelecedIssued(body: getLastIssueMDL): Promise<any> {
    const res = await this.db.executeRef('realtime_filter_last_issue', body);

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to handle realtime_filter_last_issue',
        error: res.error,
      };
    }
  }

  /**
   * POST issue/annothighlightexport: same export as transcript/annothighlightexport (the feed or
   * transcript of nSessionid, with nCaseid's name on the cover), so the same gate: 403 unless the
   * token user can see nSessionid (socket membership rule) and it belongs to nCaseid. Nothing is read
   * or written for anyone else.
   */
  async getAnnotHighlightExport(query: getAnnotHighlightEEP, user: RealtimeUser | undefined): Promise<any> {
    await assertCallerCanSeeSessions(this.db, user, [query?.nSessionid], query?.nCaseid);
    query['ref'] = 2;
    const res = await this.db.executeRef(
      'realtime_get_issue_annotation_highlight_export',
      query,
    );
    if (res.success) {
      const data = await this.exportService.exportFile(query, res.data);
      return data;
    } else {
      return {
        msg: -1,
        value: 'Failed to handle realtime_filter_last_issue',
        error: res.error,
      };
    }
  }

  /**
   * et_realtime_demo_issues_delete deletes the caller's marks on the demo session of nCaseid, or creates that session,
   * and seeds the case's Unassigned claim and issue: Task 19 lets only a member of that case (or an admin) run it.
   */
  async deleteDemoIssueDetails(param: any, caller: string | undefined): Promise<any> {
    if (!caller) return missingCaller();
    const nCaseid = objectIdOf(param?.nCaseid, 'A case id is required');
    await assertCallerCanChangeCaseObjects(this.db, caller, 'case', [nCaseid], 'You are not permitted to change this case');
    // Fix round 1 (M5): the SP deletes the marks of its nUserid: always the token user, never the body's.
    const res = await this.db.executeRef('realtime_demo_issues_delete', { ...param, nUserid: caller });

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to delete issue category',
        error: res.error,
      };
    }
  }

  async updateIssueDetail(param: defaultSetupReq): Promise<any> {
    const res = await this.db.executeRef('realtime_defaultvalueupdate', param);

    if (res.success) {
      return res.data[0][0];
    } else {
      return {
        msg: -1,
        value: 'Failed to delete issue category',
        error: res.error,
      };
    }
  }

  async updateIssueDetailNote(param: updateDetailIssueNote, caller: string | undefined): Promise<any> {
    if (!caller) return missingCaller();
    // Task 19: et_realtime_issue_detail_note rewrites the note of whatever mark nIDid names: its author or an admin only.
    await assertCallerCanChangeIssueDetail(this.db, caller, param?.nIDid);
    const res = await this.db.executeRef('realtime_issue_detail_note', { ...param, nUserid: caller, nMasterid: caller });

    if (res.success) {
      return res.data[0][0];
    } else {
      return {
        msg: -1,
        value: 'Failed to delete issue category',
        error: res.error,
      };
    }
  }

  async getIssueDetail(body: annotationsReq): Promise<any> {
    try {
      const params = { ...body, ref: 2 };
      const res = await this.db.executeRef('annotations', params, 'realtime');
      if (res.success) {
        return { ref1: res.data[0], ref2: res.data[1] };
      } else {
        return {
          msg: -1,
          value: 'Failed to fetch getIssueDetailby_issue_id',
          error: res.error,
        };
      }
    } catch (error) {
      console.error('Failed to fetch issue details:', error);
      return { msg: -1, error: error.message };
    }
  }

  async getQfactList(body: GetQfactList): Promise<any> {
    const res = await this.db.executeRef(
      'realtime_navigate_get_qfact_list',
      body,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch', error: res.error };
    }
  }

  async getQmarkList(body: GetQmarkList): Promise<any> {
    const res = await this.db.executeRef(
      'realtime_navigate_get_qmarks_list',
      body,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch', error: res.error };
    }
  }

  async getAllFactList(body: GetAllFactList): Promise<any> {
    const res = await this.db.executeRef(
      'realtime_navigate_get_all_fact_list',
      body,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch', error: res.error };
    }
  }

  async checkNavigatedata(body: CheckNavigatedata): Promise<any> {
    const res = await this.db.executeRef('realtime_navigate_checkdata', body);

    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch', error: res.error };
    }
  }

  async getIssuebyid(body: IssueByidParam): Promise<any> {
    const res = await this.db.executeRef(
      'realtime_issue_by_id',
      body,
      this.realTimeSchema,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return {
        msg: -1,
        value: 'Failed to fetch issue by id',
        error: res.error,
      };
    }
  }

  /** Task 19: upserts RIssueSequence for every jIssues nIid: each issue must be on a case the caller may change. */
  async issueSequence(body: issueSequenceParam, caller: string | undefined): Promise<any> {
    if (!caller) return missingCaller();
    const ids = objectIdsOf(body?.jIssues, 'nIid', 'Issue ids are required');
    await assertCallerCanChangeCaseObjects(this.db, caller, 'issue', ids, 'You are not permitted to re-order these issues');
    let res = await this.db.executeRef(
      'realtime_handle_issue_secquence',
      body,
      this.realTimeSchema,
    );
    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch', error: res.error };
    }
  }

  
  /** Task 19: upserts RClaimSequence (and its nUserid) for every jClaims nICid: each claim must be on a case the caller may change. */
  async claimSequence(body: claimSequenceParam, caller: string | undefined): Promise<any> {
    if (!caller) return missingCaller();
    const ids = objectIdsOf(body?.jClaims, 'nICid', 'Claim ids are required');
    await assertCallerCanChangeCaseObjects(this.db, caller, 'claim', ids, 'You are not permitted to re-order these claims');
    let res = await this.db.executeRef(
      'realtime_handle_claim_secquence',
      body,
      this.realTimeSchema,
    );
    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to fetch', error: res.error };
    }
  }

  

  async deleteClaim(body: deleteClaimRequestBody, caller: string | undefined): Promise<any> {
    if (!caller) return missingCaller();
    // Task 19: et_realtime_handle_claim_delete deletes the claim nICid and its issues whatever case it is in.
    const nICid = objectIdOf(body?.nICid, 'A claim id is required');
    await assertCallerCanChangeCaseObjects(this.db, caller, 'claim', [nICid], 'You are not permitted to delete this claim');
    const parameter = {
      ...body,
      cPermission: 'SD',
      nMasterid: caller,
    };
    const res = await this.db.executeRef(
      'realtime_handle_claim_delete',
      parameter,
      this.realTimeSchema,
    );

    if (res.success) {
      return res.data[0];
    } else {
      return { msg: -1, value: 'Failed to handle claim', error: res.error };
    }
  }
  
}
