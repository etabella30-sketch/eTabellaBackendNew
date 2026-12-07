import { DbService } from '@app/global/db/pg/db.service';
import { ForbiddenException, Inject, Injectable, InternalServerErrorException, Optional } from '@nestjs/common';
import { assertCanChangeCaseObjectsAsTeam, assertCanReadFactAsTeam, CASE_OBJECT_CHECK_FAILED, CaseAccessGateService, isCaseObjectRefusal } from '@app/global/case-access';
import { KafkaGlobalService } from '@app/global/utility/kafka/kafka.shared.service';
import { FeedDataService } from '../feed-data/feed-data.service';
import type { MarkEventsService } from '../marks/mark-events.service';
import { MARK_EVENTS_SINK } from '../marks/mark-events.port';
import { LiveQfactCaptureRequest, LiveQfactContextRequest } from '../../interfaces/live-qfact-capture.dto';
import { captureLiveQfact, liveQfactContext } from './live-qfact-capture';
import type { CaptureTiming } from './live-qfact-timing';
import { UtilityService } from '../utility/utility.service';
import { assertCanEditFact, assertCanViewFact, callerCanViewFact } from '../factsheet/fact-view-gate';
import { assertCanCreateFact, assertCanEditFactLinks } from './fact-create-gate';

/** Task 31 fix round 3 (I3): insertquickfact / insertfact (and their single-call save) keep the session-assignee exception. */
const FACT_CREATE_ROUTE = { allowSessionAssignee: true } as const;
import { assertCanAddQuickMark, assertCanDeleteQuickMark } from '../session/quick-mark-gate';
import { isDomainError } from '@app/api-kernel';
import { assertCaseModeWrite, assertQfactShareWrite, assertSameTeamRecipients, FACT_NOT_VIEWABLE, isObjectId, QUICK_MARK_DELETE_REFUSED, QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL, QUICK_MARKS_EXISTING_SQL, quickUpdateLinks } from '@app/permissions';
import { PgRowQuery } from '@app/platform-cloud';
import { normalizeShareRecipients, shareListJson, shareRecipientIds } from '@app/rt-features/factsheet';
import { factShareChanges, factShareWriteNotifications, priorFactShares, PriorShare } from '@app/permissions/share-notifications';

/** The refusal row of a share whose recipients are not all on the caller's teams (the Full Fact editor shows `error`). */
const CROSS_TEAM_SHARE = Object.freeze({ msg: -1, value: 'Share recipients must be on your team', error: 'cross_team_recipient', cCode: 'forbidden' });
/**
 * R4-009: the refusal row when a rule inside the write transaction (db.service: assertQfactShareWrite and the other
 * @app/permissions asserts) said no before realtime.et_fact_insert ran: the rule's own words as `value`, so the
 * controller answers them (saveRefusal) instead of the generic "Fact not inserted successfully".
 */
const refusedWrite = (res: { error?: unknown; code?: string }) => ({ msg: -1, value: String(res.error), error: 'write_refused', cCode: res.code });
import type { RealtimeUser } from '../../middleware/realtime-auth.middleware';
import {
  FactDetailReq,
  factDetailSingle,
  InsertFact,
  InsertQuickFact,
  quickfactUpdate,
  UpdatePermissionsRequestBody,
} from '../../interfaces/fact.interface';
import { schemaType } from '@app/global/interfaces/db.interface';
import { assertIssuesInCase, assertTranscriptPosition, withoutSelfShare } from './mark-write-guards';
import {
  deleteHighlightsRequestBody,
  InsertHighlightsRequestBody,
} from '../../interfaces/issue.interface';
// import { OpenFgaService } from '../open-fga/open-fga.service';
// import { FactFgaService } from '../fact-fga/fact-fga.service';
// import { IssueFgaService } from '../issue-fga/issue-fga.service';

/** $1 the new fact, $2 its Review Status code. */
export const FACT_REVIEW_STATUS_SQL = `UPDATE "FactDetail"
    SET "nReviewid" = $2
  WHERE "nFSid" = $1
    AND "nReviewid" IS DISTINCT FROM $2`;

/**
 * FACT_SAVE_SINGLE_CALL=1: a mark save is one database call (realtime.et_fact_save_quick / et_fact_save_full,
 * migration 2026-11-03_fact_save_single_call) instead of a call per step. Off by default: the venue box and any
 * database without that migration keep the step-by-step path. Read per save, so a restart is enough to switch.
 */
export function singleCallSave(): boolean {
  return process.env.FACT_SAVE_SINGLE_CALL === '1';
}

@Injectable()
export class FactService {
  realTimeSchema: schemaType = 'realtime';
  constructor(
    private db: DbService,
    private utility: UtilityService,
    @Optional() private feedData?: FeedDataService,
    @Optional() @Inject(MARK_EVENTS_SINK) private markEvents?: MarkEventsService,
    @Optional() private kafka?: KafkaGlobalService,
    // private openFga: OpenFgaService,
    // private factFga: FactFgaService,
    // private issueFga: IssueFgaService,
    // fact/detail's case-team rule (Task 20 fix round 3, B2): CaseAccessModule is global in RealtimeServerModule, so Nest
    // injects it; @Optional only for the specs that build FactService in a module without it (the access limit then
    // cannot pass while CASE_ACCESS_ENFORCE is on: fails closed).
    @Optional() private gate?: CaseAccessGateService,
  ) { }

  liveCaptureContext(target: LiveQfactContextRequest, user: RealtimeUser) {
    return liveQfactContext(this.db,target,user);
  }

  async captureLiveLine(body: LiveQfactCaptureRequest, user: RealtimeUser, timing?: CaptureTiming) {
    // A capture that files the QFACT in a Private Group tells the user's own sockets (userId only, queued until COMMIT).
    const groupChanged = (userId: string) => this.kafka?.sendMessage('private-groups-changed',{userId});
    const result = await captureLiveQfact(this.db,this.feedData,body,user,Date.now(),timing,groupChanged);
    if (result.msg===1 && !('replayed' in result && result.replayed)) {
      // Capture groups are private and untouched; edited/shared groups are never
      // changed here. Publish only after the atomic save has committed, including
      // removal of the last line (there is then no surviving fact audience).
      this.markEvents?.changed({nSesid:body.nSesid,users:[user.userId],kind:'F',by:user.userId});
    }
    return result;
  }

  /**
   * When a fact is created on a published-transcript session, the coords the
   * user just selected ARE transcript coords — so seed jTCordinates directly
   * from jCordinates instead of waiting for annot-transfer to rematch lines.
   * Without this, et_marks (and the published-view CASE in et_navigate_get_all
   * / et_marknav_doclinks / et_factsheet_detail / et_fact_get_detail_single
   * / et_navigate_factlist / et_navigate_facts_bycompany) would filter the
   * new fact out on transcript view — they require
   * jTCordinates IS NOT NULL AND cTransferStatus IS DISTINCT FROM 'O'.
   *
   * Also seeds nTPage/nTLine and stamps cTransferStatus='T' so the new
   * row's published-view (page, line) returned by those SPs matches the
   * draft (page, line) the user just selected — without this, the row
   * survives the orphan filter but comes back with nPage=NULL/nLine=NULL
   * because the SPs CASE on bIsTranscipt and read from nTPage/nTLine.
   *
   * Detects BOTH publish paths (per 2026-05-09 migration):
   *   A. RT publish:    cStatus='P'
   *   B. Upload publish: isTranscript=true AND isUploaded=true
   * The OR matches the same expression et_realtime_sessiondata uses to
   * compute "isTrans" — without it, sessions published via the upload
   * path (cStatus='C' but flags set) would skip seeding and any new
   * facts created on them would be invisible on the published view.
   *
   * Idempotent: jTCordinates IS NULL gate makes it a no-op for already-
   * seeded rows (whether seeded here or by run3.py).
   */
  async markAsTranscriptIfPublished(nSesid: string, nFSid: string): Promise<void> {
    if (!nSesid || !nFSid) return;
    try {
      await this.db.rowQuery(
        `UPDATE "FactDetail" fd
            SET "jTCordinates"    = fd."jCordinates",
                "nTPage"          = fd."nPage",
                "nTLine"          = fd."nLine",
                "cTransferStatus" = 'T'
          WHERE fd."nFSid" = $1
            AND fd."jTCordinates" IS NULL
            AND EXISTS (
              SELECT 1 FROM "RSessionMaster" s
               WHERE s."nSesid" = $2
                 AND (
                   s."cStatus" = 'P'
                   OR (s."isTranscript" = true AND s."isUploaded" = true)
                 )
            )`,
        [nFSid, nSesid],
      );
    } catch (err) {
      console.error('[fact] markAsTranscriptIfPublished error:', err);
    }
  }
  /**
   * The Review Status picked in the Full Fact dialog (nRv, a Codemaster cat 27 id). On a database
   * whose realtime.et_fact_insert_detail predates the fact-fields baseline the SP does not read it:
   * fact/insertfact answered msg 1 and FactDetail.nReviewid stayed NULL (found live 2026-09-30, the
   * dialog's "In Review" / "Finalized" was lost). Written here once the detail row exists, so the
   * choice is kept whichever SP version is installed; 0 / absent leaves the default (Open).
   */
  async saveReviewStatus(nFSid: string, nRv: unknown): Promise<void> {
    if (!nFSid || typeof nRv !== 'number' || !Number.isInteger(nRv) || nRv <= 0 || nRv > 2147483647) return;
    try {
      await this.db.rowQuery(FACT_REVIEW_STATUS_SQL, [nFSid, nRv]);
    } catch (err) {
      console.error('[fact] saveReviewStatus error:', err);
    }
  }

  async getFactDetailById(query: FactDetailReq): Promise<any> {
    // Same bCanView gate as factsheet/detail: et_fact_get_detail_single filters on nFSid alone.
    await assertCanViewFact(this.db, query.nMasterid, query.nFSid);
    // Task 20 fix round 3 (B2; owner 2026-12-05 "Yes, same rule"): then the FACT's case team (platform admin, ACTIVE
    // member, or the owner assigned to a session of the case) and its access limit, before the SP. One id, so a refusal
    // is this route's 403 in the view rule's words; a failed look-up its 500 (fixed text).
    try {
      await assertCanReadFactAsTeam(this.gate, this.db, query.nMasterid, query.nFSid, FACT_NOT_VIEWABLE);
    } catch (error) {
      if (isCaseObjectRefusal(error, FACT_NOT_VIEWABLE)) throw new ForbiddenException(FACT_NOT_VIEWABLE);
      if (error instanceof InternalServerErrorException) throw new InternalServerErrorException(CASE_OBJECT_CHECK_FAILED);
      throw error;
    }
    query['ref'] = 3;
    let res = await this.db.executeRef(
      'fact_get_detail_single',
      query,
      this.realTimeSchema,
    );
    if (res.success) {
      return res.data;
    } else {
      return { msg: -1, value: 'Failed ', error: res.error };
    }
  }

  async quickfactUpdate(body: quickfactUpdate, user?: RealtimeUser): Promise<any> {
    // et_fact_quick_update rewrites FactDetail / FMContact / FMIssue by nFSid alone, so the edit
    // right is checked first: the bCanEdit rule factsheet/save uses (owner or edit share).
    await assertCanEditFact(this.db, body.nMasterid, body.nFSid);
    // Task 31 fix round 4: it also rewrites FMContact from jContacts. The contacts it would add are of the fact's case,
    // and a session assignee edits only their own unshared fact with no contact. The actor is the token user (the
    // auth middleware replaced any client nMasterid with it), as the edit right above.
    await assertCanEditFactLinks(this.db, user ?? { userId: body.nMasterid, isAdmin: false }, body.nFSid, quickUpdateLinks(body));
    try {
      const res = await this.db.executeRef(
        'fact_quick_update',
        body,
        this.realTimeSchema,
      );
      if (res.success) {
        return res.data[0];
      } else {
        return { msg: -1, value: 'Update failed', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Update failed', error: error };
    }
  }

  /**
   * Task 26 (C1 reads, audit §3.2): the read rule of the single-FACT list reads (factcontact, factshared, facttask).
   * The fact view rule (callerCanViewFact; its 500 / 404 still throw), then Task 20 fix round 3 B2's rule
   * (assertCanReadFactAsTeam: platform admin, ACTIVE member of the FACT's case, or the FACT's owner assigned to a
   * session of that case) and the access limit of that case. false for either refusal (the route answers its empty
   * body, no SP); a failed look-up is a 500 with fixed text; the limit's 403 / 503 pass.
   */
  private async callerCanReadFactAsTeam(query: factDetailSingle): Promise<boolean> {
    if (!(await callerCanViewFact(this.db, query.nMasterid, query.nFSid))) return false;
    try {
      await assertCanReadFactAsTeam(this.gate, this.db, query.nMasterid, query.nFSid, FACT_NOT_VIEWABLE);
      return true;
    } catch (error) {
      if (isCaseObjectRefusal(error, FACT_NOT_VIEWABLE)) return false;
      if (error instanceof InternalServerErrorException) throw new InternalServerErrorException(CASE_OBJECT_CHECK_FAILED);
      throw error;
    }
  }

  async getFactcontact(query: factDetailSingle): Promise<any> {
    // List read: a caller who may not view the fact gets the SP's empty result, not a 403
    // (see callerCanViewFact: the legacy app redirects 403s to its dashboard).
    if (!(await this.callerCanReadFactAsTeam(query))) return [];
    try {
      const res = await this.db.executeRef(
        'fact_get_contact',
        query,
        this.realTimeSchema,
      );
      if (res.success) {
        return res.data[0];
      } else {
        return { msg: -1, value: 'Fetch failed', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Fetch failed', error: error };
    }
  }

  async getFactshared(query: factDetailSingle): Promise<any> {
    // List read, as getFactcontact. The legacy task table reads this for a task's fact, which the
    // assignee may not be allowed to view.
    if (!(await this.callerCanReadFactAsTeam(query))) return [];
    try {
      // const permissions = await this.factFga.getFactUserPermissions(
      //   query.nFSid,
      // );
      // console.log('Fact SHared users', permissions)
      // query['jPermittedUsers'] = permissions;
      // console.log('jPermittedUsers', query['jPermittedUsers']);
      const res = await this.db.executeRef(
        'fact_get_shared',
        query,
        this.realTimeSchema,
      );
      if (res.success) {
        return res.data[0];
      } else {
        return { msg: -1, value: 'Fetch failed', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Fetch failed', error: error };
    }
  }

  /**
   * Content rules every new transcript QFact / Fact meets (Day 3 load QA 2026-10-29): its lines exist,
   * its issues are this case's, and the share list does not name its own creator.
   */
  private async assertMarkContent(body: InsertQuickFact | InsertFact, user: RealtimeUser | undefined): Promise<void> {
    assertTranscriptPosition(body, this.feedData);
    await assertIssuesInCase(this.db, body);
    body.jUsers = withoutSelfShare(body.jUsers, user?.userId) as string;
  }

  async insertQuickFact(body: InsertQuickFact, user: RealtimeUser | undefined): Promise<any> {
    // et_fact_insert stores the client's nCaseid / nBDid / nSesid as given: case membership (or a
    // global admin) and the document / session belonging to that case are checked first (403 / 500).
    await assertCanCreateFact(this.db, user, body, FACT_CREATE_ROUTE);
    await this.assertMarkContent(body, user);
    try {
      const res = await this.db.executeRef(
        'fact_insert',
        body,
        this.realTimeSchema,
      );
      if (res.success) {
        return res.data[0][0];
      } else {
        return { msg: -1, value: 'Fact insert  failed', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Fact insert  failed', error: error };
    }
  }

  /**
   * A QFact (`quick`) or Full Fact (`full`) saved in one database call (user 2026-11-03: the step-by-step save was ~30
   * round trips, 1.06 s on live). The same checks as the step-by-step path, once: the create gate (alone first), the
   * content and team-share checks, then the write checks executeRef ran before every step — for a new fact the
   * `fact_insert` check covers them all (a QFact's later steps return early; a Fact's repeat its Advanced-mode check).
   * The database function runs the existing procedures in the same order, in one transaction: a failure saves nothing.
   */
  async saveFactSingleCall(kind: 'quick' | 'full', body: InsertQuickFact | InsertFact, user: RealtimeUser | undefined): Promise<any> {
    await assertCanCreateFact(this.db, user, body, FACT_CREATE_ROUTE);
    await this.assertMarkContent(body, user);
    const list = normalizeShareRecipients(body.jUsers);
    const refusal = await this.refuseCrossTeamShare(body.nCaseid, user?.userId ?? (body as any).nMasterid, list);
    if (refusal) return refusal;
    const rows = new PgRowQuery(this.db);
    try {
      await assertQfactShareWrite(rows, 'fact_insert', body as any);
      await assertCaseModeWrite(rows, 'fact_insert', body as any);
    } catch (error) {
      if (isDomainError(error)) return { msg: -1, value: error.message, code: error.code };
      throw error;
    }
    const res = await this.db.executeRef(
      kind === 'quick' ? 'fact_save_quick' : 'fact_save_full',
      { ...body, jUsers: shareListJson(list) },
      this.realTimeSchema,
    );
    if (!res.success) return { msg: -1, value: 'Fact insert failed', error: res.error };
    const saved = res.data?.[0]?.[0];
    if (!saved?.nFSid) return { msg: -1, value: 'Fact insert failed' };
    // As insertFactteam for a new fact: everyone on the share list is a new recipient.
    if (list.length) {
      try {
        const actor = (body as any).nMasterid;
        const notifications = await factShareWriteNotifications(rows, saved.nFSid, actor, factShareChanges(new Map(), list, actor));
        if (notifications.length) this.utility.sendNotification(notifications, actor);
      } catch { /* a notification never fails the save */ }
    }
    return saved;
  }

  async insertFactDetail(body: any): Promise<any> {
    try {
      const res = await this.db.executeRef(
        'fact_insert_detail',
        body,
        this.realTimeSchema,
      );
      if (res.success) {
        return res.data[0];
      } else {
        return {
          msg: -1,
          value: 'Fact detail insert failed ',
          error: res.error,
        };
      }
    } catch (error) {
      return { msg: -1, value: 'Fact detail insert failed ', error: error };
    }
  }

  async insertFactissues(body: any): Promise<any> {
    try {
      const res = await this.db.executeRef(
        'fact_insert_issues',
        body,
        this.realTimeSchema,
      );
      if (res.success) {
        // Invalidate issue caches for issues currently linked to this fact
       /* try {
          const factId = body.nFSid || body.nFactId || body.nFSId;
          if (factId) {
            const listRes = await this.openFga.listObjects({
              user: `fact:${factId}`,
              relation: 'in_fact',
              type: 'issue',
            });
            const ISSUE_RE = /^issue:(?:"(.+)"|(.+))$/;
            const issueIds = (listRes.objects ?? []).map((o) => {
              const m = ISSUE_RE.exec(o);
              return m ? (m[1] ?? m[2]) : o.replace(/^issue:/, '');
            });
            if (issueIds.length) {
              await this.issueFga.invalidateIssuesInFactCaches(issueIds);
              await Promise.all(
                issueIds.map((id) => this.issueFga.invalidateUserCachesForIssue(id)),
              );
            } else {
              // Clear snapshot at least if we cannot resolve per-issue
              await this.issueFga.invalidateIssuesInFactCaches([]);
            }
          } else {
            // No fact id in body; clear snapshot cache as a safe fallback
            await this.issueFga.invalidateIssuesInFactCaches([]);
          }
        } catch (e) {
          console.error('Fact issues invalidation error', e);
        }*/
        return true;
      } else {
        return {
          msg: -1,
          value: 'Fact issues insert failed ',
          error: res.error,
        };
      }
    } catch (error) {
      return { msg: -1, value: 'Fact issues insert failed ', error: error };
    }
  }

  async insertFactcontact(body: any): Promise<any> {
    try {
      const res = await this.db.executeRef(
        'fact_insert_contact',
        body,
        this.realTimeSchema,
      );
      if (res.success) {
        return true;
      } else {
        return {
          msg: -1,
          value: 'Fact contact insert failed ',
          error: res.error,
        };
      }
    } catch (error) {
      return { msg: -1, value: 'Fact contact insert failed ', error: error };
    }
  }

  async insertFact(body: InsertFact, user: RealtimeUser | undefined): Promise<any> {
    // Same create gate as insertQuickFact, before et_fact_insert or any other write.
    await assertCanCreateFact(this.db, user, body, FACT_CREATE_ROUTE);
    await this.assertMarkContent(body, user);
    // 7b item 4: the share list is checked against the team rule BEFORE the fact exists, so a refused share writes nothing.
    const refusal = await this.refuseCrossTeamShare(body.nCaseid, user?.userId, body.jUsers);
    if (refusal) return refusal;
    try {
      const res = await this.db.executeRef(
        'fact_insert',
        body,
        this.realTimeSchema,
      );
      if (res.success) {
        const fact = res.data[0][0];
        /* console.log('fact', fact);
        const tuples = [];
        let issueIds: string[] = [];

        // 1. Owner tuple via FactFgaService (ensures cache invalidation)
        if (fact.nFSid && body.nMasterid) {
          await this.factFga.createFactPermissions(fact.nFSid, body.nMasterid);
        }

        // 2. Freeze issues for this fact so owners can't delete when linked
        if (fact.nFSid) {
          tuples.push({
            user: 'user:*',
            relation: 'freeze_issues',
            object: `fact:${fact.nFSid}`,
          });
        }

        if (fact.nFSid && body.jIssues) {
          issueIds = [];

          try {
            const parsed = JSON.parse(body.jIssues);

            if (Array.isArray(parsed)) {
              issueIds = parsed.flat().map((x: any) => String(x));
            }
          } catch (e) {
            // fallback: handle CSV string 1,2,3
            issueIds = body.jIssues.split(',').map((x) => x.trim());
          }

          issueIds.forEach((issueId) => {
            if (issueId && issueId !== '0') {
              tuples.push({
                user: `fact:${fact.nFSid}`,
                relation: 'in_fact',
                object: `issue:${issueId}`,
              });
            }
          });
          //   if (fact.nFSid) {
          //     tuples.push({
          //       user: 'user:*',
          //       relation: 'freeze_issues',
          //       object: `fact:${fact.nFSid}`,
          //     });
          //   }
        }

        // 3. Write tuples to FGA
        if (tuples.length > 0) {
          console.log('\n\n\nInserting fact tuples', tuples);
          await this.openFga.writeTuplesSafe(tuples);
          // Invalidate issue caches impacted by in_fact links
          if (issueIds.length > 0) {
            await this.issueFga.invalidateIssuesInFactCaches(issueIds);
            await Promise.all(
              issueIds.map((id) => this.issueFga.invalidateUserCachesForIssue(id))
            );
          }
        }*/
        return fact;
      } else {
        if (res.code === 'forbidden') return refusedWrite(res);
        return { msg: -1, value: 'Failed ', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Failed ', error: error };
    }
  }

  async insertFactlink(body: any): Promise<any> {
    try {
      const res = await this.db.executeRef(
        'fact_insert_links',
        body,
        this.realTimeSchema,
      );
      if (res.success) {
        return true;
      } else {
        return { msg: -1, value: 'Fact link insert failed ', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Fact link insert failed ', error: error };
    }
  }
  async insertFacttask(body: any): Promise<any> {
    try {
      const res = await this.db.executeRef(
        'fact_insert_task',
        body,
        this.realTimeSchema,
      );
      if (res.success) {
        return true;
      } else {
        return { msg: -1, value: 'Fact task insert failed ', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Fact task insert failed ', error: error };
    }
  }

  /**
   * The refusal row when a share list names someone outside the caller's teams on the case (the shared team rule),
   * the failure row on a lookup fault, null to proceed. Bare ids and objects alike (normalizeShareRecipients).
   */
  private async refuseCrossTeamShare(nCaseid: unknown, callerId: string | undefined, jUsers: unknown): Promise<any | null> {
    const recipients = callerId ? shareRecipientIds(normalizeShareRecipients(jUsers), callerId) : [];
    if (!recipients.length) return null;
    try {
      await assertSameTeamRecipients(new PgRowQuery(this.db), typeof nCaseid === 'string' ? nCaseid : '', callerId, recipients);
      return null;
    } catch (error) {
      if (isDomainError(error) && error.code === 'forbidden') return { ...CROSS_TEAM_SHARE };
      return { msg: -1, value: 'Fact team insert failed ', error: 'team_scope_lookup_failed' };
    }
  }

  async insertFactteam(body: any): Promise<any> {
    // One share-list shape for realtime.et_fact_insert_team (7b item 4); the team rule again, in case this is called alone.
    const list = normalizeShareRecipients(body?.jUsers);
    const refusal = await this.refuseCrossTeamShare(body?.nCaseid, body?.nMasterid, list);
    if (refusal) return refusal;
    try {
      const rows = new PgRowQuery(this.db);
      let prior: Map<string, PriorShare> | null = null;
      try { prior = await priorFactShares(rows, body.nFSid); } catch { /* Unknown prior access is not a new grant. */ }
      const res = await this.db.executeRef(
        'fact_insert_team',
        { ...body, jUsers: shareListJson(list) },
        this.realTimeSchema,
      );

      if (res.success) {
        try {
          // R4-004: new recipients (FS), re-levelled ones (FS-LEVEL) and dropped ones (FS-REMOVED); this route is the full replacement.
          const notificationlist = prior
            ? await factShareWriteNotifications(rows, body.nFSid, body.nMasterid, factShareChanges(prior, list, body.nMasterid)) : [];
          if (notificationlist.length) {
            this.utility.sendNotification(notificationlist, body.nMasterid);
          }
        } catch (error) { }
       /* try {
          if (body.jUsers) {
            const users = JSON.parse(body.jUsers);
            if (users?.length)
              await this.insertFGATuples(body.nFSid, users);
          }
        } catch (error) {
        }*/


        return true;
      } else {
        return { msg: -1, value: 'Fact team insert failed ', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Fact team insert failed ', error: error };
    }
  }

  async getFacttask(query: factDetailSingle): Promise<any> {
    // List read, as getFactcontact. Empty result = the three empty cursors of et_fact_get_task.
    if (!(await this.callerCanReadFactAsTeam(query))) return [[], [], []];
    try {
      query['ref'] = 3;
      const res = await this.db.executeRef('fact_get_task', query);
      if (res.success) {
        return res.data;
      } else {
        return { msg: -1, value: 'Fetch failed', error: res.error };
      }
    } catch (error) {
      return { msg: -1, value: 'Fetch failed', error: error };
    }
  }

  async insertHighlights(
    body: InsertHighlightsRequestBody,
    permission: 'I' | 'D',
    user: RealtimeUser | undefined,
  ): Promise<any> {
    // A quick mark belongs to the caller: the token user, so a client-sent nUserid never picks the owner. One write
    // path for fact/insertHighlights and issue/insertHighlights since 7b / D8 (realtime.et_qmark_handler now writes
    // the map row, the coordinates and answers pageData, as the public SP did).
    const owner = user?.userId ?? body?.nMasterid;
    if (!owner) {
      return { msg: -1, value: 'Failed to handle issue highlights', error: 'Missing user' };
    }
    // et_qmark_handler stores the client's nCaseid / nSessionid as given: 403 (or 500) before the
    // insert unless the caller can see the session and it belongs to that case.
    await assertCanAddQuickMark(this.db, user, body);
    const parameter = { ...body, nUserid: owner, nMasterid: owner, permission: permission };
    const res = await this.db.executeRef(
      'qmark_handler',
      parameter,
      this.realTimeSchema,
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

  /**
   * Task 26 (C1 writes, audit §3.2): the quick-mark deletes (fact/deleteHighlights, also the box relay row
   * fact.quickmark.delete with the person's edge token; issue/deleteHighlights; issue/removemultihighlights). All or
   * nothing, for the verified caller, before the owner rule: a platform admin, an ACTIVE member of every mark's case,
   * or the mark's owner assigned to a session of that case (QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL); a mark with no case
   * is refused for a non-admin. Then the access limit of those cases (403 case_access_ended / 503 pass). A refusal is
   * the owner rule's own 403 words; a failed look-up a 500 with fixed text.
   * Fix round 1 (review I-1, controller ruling 2026-12-06): ids with no RHighlights row (QUICK_MARKS_EXISTING_SQL) are
   * left out of the check, as the owner rule leaves them (a missing row has nothing to protect), so a retry from a
   * second device or a stale tab is the quiet success it was; the SP deletes nothing for them. An EXISTING mark with no
   * case is still refused for a non-admin. A failed existence look-up is the same 500, and nothing is deleted.
   */
  async assertCanDeleteQuickMarksAsTeam(userId: unknown, nHids: readonly unknown[]): Promise<void> {
    if (!isObjectId(userId) || !nHids.length || !nHids.every((id) => isObjectId(id))) throw new ForbiddenException(QUICK_MARK_DELETE_REFUSED);
    const existing = await this.existingQuickMarks(nHids as readonly string[]);
    if (!existing.length) return;
    try {
      await assertCanChangeCaseObjectsAsTeam(this.gate, this.db, 'quickMark', userId, existing, QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL, QUICK_MARK_DELETE_REFUSED);
    } catch (error) {
      if (isCaseObjectRefusal(error, QUICK_MARK_DELETE_REFUSED)) throw new ForbiddenException(QUICK_MARK_DELETE_REFUSED);
      if (error instanceof InternalServerErrorException) throw new InternalServerErrorException(CASE_OBJECT_CHECK_FAILED);
      throw error;
    }
  }

  /** The ids among `nHids` (uuids) whose quick mark still exists, as asked; a failed look-up is a 500 (error logged only). */
  private async existingQuickMarks(nHids: readonly string[]): Promise<string[]> {
    let rows: Array<{ nHid?: unknown }>;
    try {
      const res: any = await this.db.rowQuery(QUICK_MARKS_EXISTING_SQL, [[...new Set(nHids.map((id) => id.toLowerCase()))]]);
      if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
      rows = res.data;
    } catch (error) {
      console.error('quick-mark existence look-up failed:', (error as Error)?.message ?? error);
      throw new InternalServerErrorException(CASE_OBJECT_CHECK_FAILED);
    }
    const found = new Set(rows.map((row) => (typeof row?.nHid === 'string' ? row.nHid.toLowerCase() : '')));
    return nHids.filter((id) => found.has(id.toLowerCase()));
  }

  async deleteHighlights(
    body: deleteHighlightsRequestBody,
    permission: 'I' | 'D',
    isAdmin = false,
  ): Promise<any> {
    // Task 26 (C1 writes): first the case team of the mark (assertCanDeleteQuickMarksAsTeam); a failed look-up
    // answers the failure row, never a delete. Its 403s (refusal, access limit) and 503 pass.
    try {
      await this.assertCanDeleteQuickMarksAsTeam(body.nMasterid, [body.nHid]);
    } catch (error) {
      if (error instanceof InternalServerErrorException) return { msg: -1, value: 'Failed to handle issue highlights', error: CASE_OBJECT_CHECK_FAILED };
      throw error;
    }
    // et_qmark_handler deletes by nHid alone, so the shared owner rule runs first (owner or platform admin; a
    // failed owner lookup answers the failure row, never a delete).
    try {
      await assertCanDeleteQuickMark(this.db, { userId: String(body.nMasterid ?? ''), isAdmin }, body.nHid);
    } catch (error) {
      if (error instanceof ForbiddenException) throw error;
      return { msg: -1, value: 'Failed to handle issue highlights', error: (error as Error)?.message ?? error };
    }
    // Check conversion only after authorization, without exposing another owner's mark.
    const converted=await this.db.rowQuery('SELECT "nFSid" FROM "QfactLegacyConversion" WHERE "nHid"=$1::uuid AND "bActive"',[body.nHid]);
    if(!converted.success) return {msg:-1,value:'The mark could not be checked. Please retry.'};
    if(converted.data?.length) return {msg:-1,value:'This mark is now a QFACT. Reload and use the QFACT editor to change it.'};
    const parameter = { ...body, permission: permission };
    const res = await this.db.executeRef(
      'qmark_handler',
      parameter,
      this.realTimeSchema,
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

  /*async updatePermissions(body: UpdatePermissionsRequestBody): Promise<any> {
    const { nFSid, selectedUsers } = body;

    // Build tuples based on permissions
    const tuples = [];

    for (const user of selectedUsers) {
      const userRef = `user:${user.nUserid}`;
      const factRef = `fact:${nFSid}`;

      if (user.canEdit) {
        tuples.push({
          user: userRef,
          relation: 'editor',
          object: factRef,
        });
      }

      if (user.canReshare) {
        tuples.push({
          user: userRef,
          relation: 'sharer',
          object: factRef,
        });
      }

      if (user.canComment) {
        tuples.push({
          user: userRef,
          relation: 'commentor',
          object: factRef,
        });
      }
    }

    if (tuples.length) {
      const res = await this.openFga.writeTuplesSafe(tuples);
      if (res) {
        return {
          msg: 1,
          value: 'Fact permissions updated successfully',
        };
      }
    }
  }*/

/*   async getPermissions(nFactid: string, users: { nUserid: string }[]) {
    const factRef = `fact:${nFactid}`;

    const results = [];

    for (const u of users) {
      const userRef = `user:${u.nUserid}`;

      // Check if user is editor
      const editors = await this.openFga.listObjects({
        user: userRef,
        relation: 'editor',
        type: 'fact',
      });

      const sharers = await this.openFga.listObjects({
        user: userRef,
        relation: 'sharer',
        type: 'fact',
      });

      const commentor = await this.openFga.listObjects({
        user: userRef,
        relation: 'commentor',
        type: 'fact',
      });

      results.push({
        nUserid: u.nUserid,
        bCanEdit: editors.objects.includes(factRef),
        bCanReshare: sharers.objects.includes(factRef),
        bCanComment: commentor.objects.includes(factRef),
      });
    }

    return results;
  }

 async insertFGATuples(
    nFSid: string,
    users: {
      nUserid: string;
      bCanEdit: boolean;
      bCanReshare: boolean;
      bCanComment: boolean;
      bCanCopy: boolean;
    }[],
  ) {
    debugger;
    // console.log('\n\r\n\rTotal To Share', users?.length)
    const tuples = users.map((user) => {
      const userRef = `user:${user.nUserid}`;
      const factRef = `fact:${nFSid}`;

      const userTuples = [];


      userTuples.push({
        user: userRef,
        relation: 'viewer',
        object: factRef,
      });

      if (user.bCanEdit) {
        userTuples.push({
          user: userRef,
          relation: 'editor',
          object: factRef,
        });
      }

      if (user.bCanReshare) {
        userTuples.push({
          user: userRef,
          relation: 'sharer',
          object: factRef,
        });
      }

      if (user.bCanComment) {
        userTuples.push({
          user: userRef,
          relation: 'commentor',
          object: factRef,
        });
      }

      return userTuples;
    });


    // console.log('\n\r\n\r Total Tuples to insert \n', tuples?.length, tuples)

    // Flatten the array of arrays
    const flatTuples = tuples.flat();

    if (flatTuples.length) {
      await this.openFga.writeTuplesSafe(flatTuples);
    }
  }*/

}
