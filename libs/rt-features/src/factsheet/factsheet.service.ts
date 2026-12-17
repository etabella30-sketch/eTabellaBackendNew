/**
 * The live executor of the Full Fact editor, realtime-server's FactsheetService moved here (plan Phase 7a) with the
 * actor taken from the verified Caller (R4) and storage reached through SP_EXECUTOR. Behaviour is the old service's,
 * body for body:
 *  - every read runs the fact visibility rule of @app/permissions first, OUTSIDE its try/catch, so a failed lookup
 *    is the host's 500 and an unknown fact its 404; a caller who may not view the fact gets the reader's normal
 *    EMPTY result (detail: the `msg -1` refusal row) and no reader SP runs, never a 403 (the legacy app redirects
 *    403s to its dashboard);
 *  - a failed reader SP answers `{ msg: -1, value: 'Fetch failed', error }` with 200, never `[]`: the Full Fact
 *    editor took "no participants / tasks / links" for the truth once, and its save (the SP replaces the whole list)
 *    deleted them (reader code review 2026-09-30);
 *  - save checks bCanEdit through the swallowing lookup (a lookup fault answers "not authorized", as before), runs
 *    et_factsheet_submit, and with bIsUserUpdated and bCanReshare writes the share list (awaited: the fact save
 *    already succeeded, so a failed write is logged, never hidden behind "Fact updated"); the share
 *    notifications go out through EVENT_DELIVERY, which the cloud turns into the same Kafka `notification` messages
 *    UtilityService.sendNotification emitted;
 *  - R4-001 (sharing matrix 2026-10-28): the share write is the full replacement only for the fact's creator. Any
 *    other caller with reshare rights (a Can-share recipient, a platform or case admin alike) merge-adds: the SP is
 *    called with `bMerge`, the creator is dropped from the list, every flag is clamped to the caller's own rights,
 *    nothing is deleted (the caller cannot drop himself or anyone the creator chose), creator-chosen rows keep their
 *    flags and nShareBy, and the creator is told "shared onward by <name>" when somebody new was added;
 *  - unshare and delete check no permission (their SPs decide) and answer the SP row; R4-007 (RT QA 2026-10-28): an
 *    unshare whose SP deleted nothing (nRemoved 0: the creator, or someone the fact was never shared with) answers
 *    `{ msg: 0, value: 'No share to remove' }`, and a save from a Can-edit caller that names share recipients is
 *    refused up front with `{ msg: -1, value: 'Can share rights required' }` instead of silently dropping jUsers;
 *  - R4-002 (sharing matrix 2026-10-28, product decision: a platform or case admin MAY delete a colleague's Fact, the
 *    SP's admin branch stays): when the SP deleted a fact whose creator is not the caller, the creator is told "Your
 *    Fact on p<page> l<line> was deleted by <name>" (template FD, case target: the Mark is gone). The owner row is
 *    read before the SP runs; a failed lookup costs only the notice, never the delete.
 * The team rule (D3 of the plan, approved 2026-10-06; product rule: nothing crosses teams on a case), as defence in
 * depth behind the SPs:
 *  - `factsheet/shared` keeps only the rows of people on one of the caller's teams on the fact's case (plus the
 *    caller), so a share list never shows another team even if et_factsheet_shared ever did;
 *  - a save that replaces the share list refuses, BEFORE anything is written, a `jUsers` list naming anyone outside
 *    the caller's teams: the refusal row `{ msg: -1, value, error }` (201, like every refusal of the route) so the
 *    editor keeps the selection and shows why; et_fact_insert_team itself checks nothing.
 * Task 31 fix round 4 (Medium open item): et_factsheet_submit rewrites the fact's FMLinks / FMTasks / FMContact from
 * jFl / jTasks / jContacts by nFSid alone. After bCanEdit and before anything is written, assertFactEditAllowed
 * (@app/permissions fact-edit-links.ts) checks the ids the save would add against the fact's case (FACT_LINKS_SQL, as
 * create), and holds a session assignee to their own unshared fact with no link field: the refusal row
 * `{ msg: -1, value: FACT_EDIT_REFUSED }` (201, like every refusal of the route); a failed look-up is the save failure.
 * Not bound on the box (no database there): the box binds a relay adapter to the same operations port.
 */
import { Inject, Injectable, Logger } from '@nestjs/common';
import { Caller, EVENT_DELIVERY, EventDelivery, isDomainError, ROW_QUERY, RowQuery, SP_EXECUTOR, SpExecutor, SpOutcome } from '@app/api-kernel';
import {
  assertFactEditAllowed,
  assertSameTeamRecipients,
  callerCanViewFact,
  FACT_NOT_VIEWABLE,
  FACT_EDIT_CHECK_FAILED,
  FACT_EDIT_REFUSED,
  FACT_PERMISSIONS_SP,
  factCaseOf,
  FactPermissionRow,
  keepSameTeamUsers,
  outsideCallerTeams,
  factsheetSaveLinks,
  factsheetSaveShares,
  TEAM_SCOPE_LOOKUP_FAILED,
} from '@app/permissions';

import type { FactsheetQueryFields, FactsheetSaveFields } from './dto/factsheet.dto';
import type { FactsheetFailure, FactsheetOperations } from './factsheet.operations';
import { normalizeShareRecipients, ShareRecipient, shareListJson, shareRecipientIds } from './share-recipients';
import { factDeletedNotification, factResharedNotification, factShareChanges, factShareWriteNotifications, priorFactShares, PriorShare } from '@app/permissions/share-notifications';

/** factsheet/detail's answer to a caller who may not view the fact: the service's normal failure shape, no fact data. */
export const FACTSHEET_NOT_VIEWABLE: FactsheetFailure = Object.freeze({ msg: -1, value: FACT_NOT_VIEWABLE });
export const FACTSHEET_NOT_EDITABLE = 'You are not authorized to edit this fact';
/**
 * R4-007 (RT QA 2026-10-28): a Can-edit caller (bCanEdit, no bCanReshare) who sends a share list is told so, before
 * anything is written, instead of the save silently dropping jUsers and answering "Fact updated".
 */
export const FACTSHEET_NOT_RESHAREABLE = 'Can share rights required';
export const FACTSHEET_NOT_RESHAREABLE_REFUSAL: FactsheetFailure = Object.freeze({ msg: -1, value: FACTSHEET_NOT_RESHAREABLE, error: 'reshare_rights_required' });
/**
 * R4-007: factsheet/unshare when the caller held no share of the fact (its creator, or someone it was never shared
 * with): `msg 0`, not the SP's old "Unshared". realtime.et_factsheet_unshare_withme answers the rows it deleted as
 * nRemoved (migrations/dev_etabella_tech_uuid_2026-10-28_factsheet_unshare_rowcount.sql); an SP that does not yet
 * (prod until migrated) keeps answering msg 1, as before.
 */
export const NO_SHARE_TO_REMOVE = 'No share to remove';
export const NO_SHARE_TO_REMOVE_ROW = Object.freeze({ msg: 0, value: NO_SHARE_TO_REMOVE });
export const FETCH_FAILED = 'Fetch failed';
export const SAVE_FAILED = 'Failed to save';
/** The save refusal for a share list that names someone outside the caller's teams (D3); shown by the editor as is. */
export const CROSS_TEAM_SHARE = 'Share recipients must be on your team';
export const CROSS_TEAM_SHARE_REFUSAL: FactsheetFailure = Object.freeze({ msg: -1, value: CROSS_TEAM_SHARE, error: CROSS_TEAM_SHARE });
/** Task 31 fix round 4: the save refusal for a link outside the fact's case, or an assignee's edit beyond their own unshared fact. */
export const FACT_EDIT_REFUSAL: FactsheetFailure = Object.freeze({ msg: -1, value: FACT_EDIT_REFUSED, error: 'fact_edit_refused' });

/** The SPs, by route, all in the realtime schema. */
export const FACTSHEET_SP = Object.freeze({
  detail: 'factsheet_detail',
  shared: 'factsheet_shared',
  issues: 'factsheet_issues',
  contacts: 'factsheet_contacts',
  tasks: 'factsheet_tasks',
  links: 'factsheet_links',
  annotation: 'getfact_annotation',
  save: 'factsheet_submit',
  share: 'fact_insert_team',
  unshare: 'factsheet_unshare_withme',
  remove: 'factsheet_delete',
});

/** One recipient of a share, as et_fact_insert_team lists them in its `jNotify`. */
interface ShareNotice {
  nUserid?: unknown;
  cType?: unknown;
  [key: string]: unknown;
}

const fetchFailed = (error: unknown): FactsheetFailure => ({ msg: -1, value: FETCH_FAILED, error });
const saveFailed = (error: unknown): FactsheetFailure => ({ msg: -1, value: SAVE_FAILED, error });

/**
 * The SP parameters: the request's own fields with the verified caller as nMasterid, the key the SPs read, and the
 * actor fields a client may have sent dropped. Keys are kept exactly as the request carried them (an absent nFSid
 * stays absent), as the old service passed its DTO through. `bMerge` (et_fact_insert_team's merge switch, R4-001) is
 * the service's own decision, never the client's: the live hosts' validation pipe already refuses it (400), this
 * strip covers the box relay too.
 */
export function withActor(caller: Caller, fields: FactsheetQueryFields): Record<string, unknown> {
  const { nMasterid: _ignoredMaster, nUserid: _ignoredUser, bMerge: _ignoredMerge, ...rest } = fields as Record<string, unknown>;
  return { ...rest, nMasterid: caller.userId };
}

/** Whether the et_fact_permissions row names the caller as the fact's creator; an absent owner id is "not the creator" (merge mode, fail-safe). */
export function isFactCreator(permission: Pick<FactPermissionRow, 'nUserid'>, caller: Pick<Caller, 'userId'>): boolean {
  return typeof permission.nUserid === 'string' && permission.nUserid.toLowerCase() === caller.userId.toLowerCase();
}

/**
 * The share list a non-creator may send to et_fact_insert_team in merge mode (R4-001): the creator never gets a row,
 * and no recipient gets a right the caller does not hold himself. The SP adds to the list and never deletes from it,
 * so the owner's rows, and the caller's own, stay whatever the editor sent.
 */
export function mergeShareRecipients(list: readonly ShareRecipient[], permission: FactPermissionRow, ownerId: string | undefined): ShareRecipient[] {
  const owner = ownerId?.toLowerCase();
  return list
    .filter((row) => row.nUserid.toLowerCase() !== owner)
    .map((row) => ({
      ...row,
      bCanEdit: row.bCanEdit && permission.bCanEdit === true,
      bCanReshare: row.bCanReshare && permission.bCanReshare === true,
      bCanComment: row.bCanComment && permission.bCanComment === true,
    }));
}

@Injectable()
export class FactsheetService implements FactsheetOperations {
  private readonly logger = new Logger(FactsheetService.name);

  constructor(
    @Inject(SP_EXECUTOR) private readonly sp: SpExecutor,
    @Inject(ROW_QUERY) private readonly rows: RowQuery,
    @Inject(EVENT_DELIVERY) private readonly events: EventDelivery,
  ) {}

  private canView(caller: Caller, query: FactsheetQueryFields): Promise<boolean> {
    return callerCanViewFact(this.sp, caller.userId, query.nFSid);
  }

  async detail(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    if (!(await this.canView(caller, query))) return { ...FACTSHEET_NOT_VIEWABLE };
    const outcome = await this.sp.call(FACTSHEET_SP.detail, withActor(caller, query), 'realtime');
    return outcome.ok === false ? fetchFailed(outcome.error) : outcome.cursors[0]?.[0];
  }

  /**
   * The et_fact_permissions row goes only to a caller who may view the fact (it names the owner); anyone else gets
   * factsheet/detail's refusal shape. A failed lookup keeps its own `{ msg: -1, error }` answer, and an unknown fact
   * its empty one; neither names an owner.
   */
  async permissions(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    const row = await this.fetchPermission(caller, query.nFSid);
    if (!row || row.msg === -1 || row.bCanView === true) return row;
    return { ...FACTSHEET_NOT_VIEWABLE };
  }

  /** The swallowing lookup save and permissions use: a fault is a `{ msg: -1, error }` row, never a throw. */
  private async fetchPermission(caller: Caller, nFSid: string | null | undefined): Promise<FactPermissionRow | undefined> {
    const outcome = await this.sp.call<FactPermissionRow>(FACT_PERMISSIONS_SP, { nUserid: caller.userId, nFSid });
    if (outcome.ok === false) return { msg: -1, error: outcome.error };
    return outcome.cursors[0]?.[0];
  }

  async shared(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    if (!(await this.canView(caller, query))) return [];
    const outcome = await this.sp.call<{ nUserid?: string | null }>(FACTSHEET_SP.shared, withActor(caller, query), 'realtime');
    if (outcome.ok === false) return fetchFailed(outcome.error);
    const rows = outcome.cursors[0];
    if (!Array.isArray(rows)) return rows;
    // The team rule (D3): nobody from another team on the case is listed, whatever the SP answered.
    try {
      const nCaseid = await factCaseOf(this.rows, query.nFSid);
      const outside = await outsideCallerTeams(this.rows, nCaseid, caller.userId, rows.map((row) => row?.nUserid).filter((id): id is string => typeof id === 'string'));
      return keepSameTeamUsers(rows, outside, caller.userId);
    } catch (error) {
      if (!isDomainError(error)) throw error;
      return this.readFailed(FACTSHEET_SP.shared, TEAM_SCOPE_LOOKUP_FAILED);
    }
  }

  async issues(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    if (!(await this.canView(caller, query))) return [];
    return this.firstCursor(FACTSHEET_SP.issues, withActor(caller, query));
  }

  async contacts(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    if (!(await this.canView(caller, query))) return [];
    return this.firstCursor(FACTSHEET_SP.contacts, withActor(caller, query));
  }

  async tasks(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    // Empty result = the three empty cursors of et_factsheet_tasks.
    if (!(await this.canView(caller, query))) return [[], [], []];
    const outcome = await this.sp.call(FACTSHEET_SP.tasks, { ...withActor(caller, query), ref: 3 }, 'realtime');
    return outcome.ok === false ? this.readFailed(FACTSHEET_SP.tasks, outcome.error) : outcome.cursors;
  }

  async links(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    if (!(await this.canView(caller, query))) return [];
    return this.firstCursor(FACTSHEET_SP.links, withActor(caller, query));
  }

  async annotation(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    if (!(await this.canView(caller, query))) return [];
    const outcome = await this.sp.call(FACTSHEET_SP.annotation, withActor(caller, query), 'realtime');
    return outcome.ok === false ? fetchFailed(outcome.error) : outcome.cursors[0];
  }

  /** The association reads: the first cursor, or the logged failure shape. */
  private async firstCursor(sp: string, params: Record<string, unknown>): Promise<unknown> {
    const outcome = await this.sp.call(sp, params, 'realtime');
    return outcome.ok === false ? this.readFailed(sp, outcome.error) : outcome.cursors[0];
  }

  private readFailed(sp: string, error: string): FactsheetFailure {
    this.logger.error(`${sp} failed: ${error}`);
    return fetchFailed(error);
  }

  async save(caller: Caller, body: FactsheetSaveFields): Promise<unknown> {
    const permission = await this.fetchPermission(caller, body.nFSid);
    if (!permission?.bCanEdit) return { msg: -1, value: FACTSHEET_NOT_EDITABLE };
    const params = withActor(caller, body);
    // R4-007: no reshare rights and a share list naming someone: refused explicitly, nothing written (an empty or
    // caller-only list is not a share change and saves as before).
    if (body.bIsUserUpdated && !permission.bCanReshare && FactsheetService.shareRecipientsOf(body, caller.userId).length) {
      return { ...FACTSHEET_NOT_RESHAREABLE_REFUSAL };
    }
    const replacingShares = !!body.bIsUserUpdated && !!permission.bCanReshare;
    // R4-001: only the creator replaces the share list. Anyone else with reshare rights (a Can-share recipient, a
    // platform or case admin alike) merge-adds: the SP deletes nothing, the owner gets no row, owner-chosen rows keep
    // their flags and nShareBy, and the caller cannot drop himself.
    const creator = isFactCreator(permission, caller);
    const shareParams = replacingShares && !creator
      ? { ...params, bMerge: true, jUsers: shareListJson(mergeShareRecipients(normalizeShareRecipients(body.jUsers), permission, permission.nUserid)) }
      : params;
    if (replacingShares) {
      // The team rule (D3), before the fact is written: a refused save changes nothing.
      const refusal = await this.refuseCrossTeamRecipients(caller, { nFSid: body.nFSid, jUsers: shareParams.jUsers as string | undefined });
      if (refusal) return refusal;
    }
    // Task 31 fix round 4, the last check before the write: the links it would add are of the fact's case, and a
    // session assignee edits only their own unshared fact, with no link field.
    const linkRefusal = await this.refuseFactEdit(caller, body);
    if (linkRefusal) return linkRefusal;
    const outcome = await this.sp.call(FACTSHEET_SP.save, params, 'realtime');
    if (outcome.ok === false) return saveFailed(outcome.error);
    if (replacingShares) await this.replaceShares(caller, shareParams, !creator);
    return outcome.cursors[0]?.[0];
  }

  /**
   * The recipient ids a save's jUsers names, other than the caller (the list is JSON text of `[{ nUserid, ... }]`;
   * since Phase 7b a bare id counts too, through the shared normaliser).
   */
  static shareRecipientsOf(body: Pick<FactsheetSaveFields, 'jUsers'>, callerId: string): string[] {
    return shareRecipientIds(normalizeShareRecipients(body.jUsers), callerId);
  }

  /** Task 31 fix round 4: the refusal row (forbidden) or the save failure (look-up fault) of the edit rule; null to proceed. */
  private async refuseFactEdit(caller: Caller, body: FactsheetSaveFields): Promise<FactsheetFailure | null> {
    try {
      // Fix round 5 (R4-I2): with bIsUserUpdated the save also writes jUsers; an assignee's may name only themself.
      await assertFactEditAllowed(this.rows, caller, body.nFSid, factsheetSaveLinks(body), factsheetSaveShares(body));
      return null;
    } catch (error) {
      if (!isDomainError(error)) throw error;
      if (error.code === 'forbidden') {
        this.logger.warn(`[factsheet] save of ${body.nFSid} refused: a link outside the fact's case or an assignee's edit beyond their own unshared fact`);
        return { ...FACT_EDIT_REFUSAL };
      }
      this.logger.error(`[factsheet] save of ${body.nFSid}: ${FACT_EDIT_CHECK_FAILED}`);
      return saveFailed(FACT_EDIT_CHECK_FAILED);
    }
  }

  /** The refusal row when the share list names someone outside the caller's teams; the failure row on a lookup fault; null to proceed. */
  private async refuseCrossTeamRecipients(caller: Caller, body: Pick<FactsheetSaveFields, 'nFSid' | 'jUsers'>): Promise<FactsheetFailure | null> {
    const recipients = FactsheetService.shareRecipientsOf(body, caller.userId);
    if (!recipients.length) return null;
    try {
      const nCaseid = await factCaseOf(this.rows, body.nFSid);
      if (!nCaseid) return saveFailed(TEAM_SCOPE_LOOKUP_FAILED);
      await assertSameTeamRecipients(this.rows, nCaseid, caller.userId, recipients);
      return null;
    } catch (error) {
      if (!isDomainError(error)) throw error;
      if (error.code === 'forbidden') {
        this.logger.warn(`[factsheet] share of ${body.nFSid} refused: ${(error.detail as { count?: number } | undefined)?.count ?? '?'} recipient(s) outside the caller's teams`);
        return { ...CROSS_TEAM_SHARE_REFUSAL };
      }
      return saveFailed(TEAM_SCOPE_LOOKUP_FAILED);
    }
  }

  /**
   * The share write (et_fact_insert_team: the creator's full replacement, or a non-creator's merge, `params` already
   * carrying bMerge and the owner-stripped list) and its notifications; never throws into the save. `resharedOnward`
   * (a non-creator's write) also tells the creator "shared onward by <name>" when somebody new was added. R4-004: a
   * recipient whose rights changed hears "access changed", one dropped from the list "no longer shared" (never in
   * merge mode, which deletes nothing and re-levels only the caller's own rows).
   */
  private async replaceShares(caller: Caller, params: Record<string, unknown>, resharedOnward = false): Promise<void> {
    let prior: Map<string, PriorShare> | null = null;
    try { prior = await priorFactShares(this.rows, params.nFSid); }
    catch { this.logger.warn('[factsheet] Share audience comparison unavailable; notification suppressed'); }
    let outcome: SpOutcome<{ jNotify?: unknown }>;
    try {
      outcome = await this.sp.call<{ jNotify?: unknown }>(FACTSHEET_SP.share, params, 'realtime');
    } catch (error) {
      this.logger.error(`[factsheet] share replacement crashed for ${params.nFSid}: ${(error as Error)?.message ?? error}`);
      return;
    }
    if (outcome.ok === false) {
      // A failed share replacement must not vanish silently: the fact save already succeeded, so this is the only
      // trace of the miss.
      this.logger.error(`[factsheet] fact_insert_team failed for ${params.nFSid}: ${outcome.error}`);
      return;
    }
    if (!prior) return;
    let notices: Record<string, unknown>[];
    const changes = factShareChanges(prior, normalizeShareRecipients(params.jUsers), caller.userId, { merge: resharedOnward });
    try {
      notices = await factShareWriteNotifications(this.rows, String(params.nFSid), caller.userId, changes,
        () => this.logger.warn('[factsheet] Changed share audience unavailable; access-change notices suppressed'));
    } catch { this.logger.warn('[factsheet] New share audience unavailable; notification suppressed'); return; }
    const added = changes.added;
    if (resharedOnward && added.length) {
      // R4-001: the creator learns that a colleague shared the fact onward; a failed lookup costs only his notice.
      try { notices = notices.concat(await factResharedNotification(this.rows, String(params.nFSid), caller.userId, added.length)); }
      catch { this.logger.warn('[factsheet] Fact owner unavailable; reshare notice to the creator suppressed'); }
    }
    this.publishNotices(caller, notices);
  }

  /** One notification event per notice row (recipient nUserid, template cType), the caller as nRefuserid; a failed publish is logged. */
  private publishNotices(caller: Caller, notices: readonly unknown[]): void {
    for (const notice of notices as ShareNotice[]) {
      if (!notice || typeof notice !== 'object') continue;
      try {
        this.events.publish({
          kind: 'notification',
          toUserIds: [String(notice.nUserid)],
          template: String(notice.cType),
          data: { ...notice, nRefuserid: caller.userId },
        });
      } catch (error) {
        this.logger.warn(`[factsheet] share notification not published: ${(error as Error)?.message ?? error}`);
      }
    }
  }

  async unshare(caller: Caller, body: FactsheetQueryFields): Promise<unknown> {
    const row = await this.writeRow(FACTSHEET_SP.unshare, withActor(caller, body));
    // R4-007: the SP deleted no FMShared row (nRemoved 0): the caller held no share, so nothing was unshared.
    if (row && typeof row === 'object' && Number((row as { nRemoved?: unknown }).nRemoved) === 0) return { ...NO_SHARE_TO_REMOVE_ROW };
    return row;
  }

  /**
   * R4-002: the SP decides (creator, platform admin or case admin); when it deleted a fact of somebody else's, that
   * creator is told who deleted it. The owner row is read BEFORE the SP (et_factsheet_delete removes FactMaster and
   * FactDetail) and published only on the SP's msg 1 (a refusal or a failure tells nobody).
   */
  async remove(caller: Caller, body: FactsheetQueryFields): Promise<unknown> {
    const params = withActor(caller, body);
    let notices: Record<string, unknown>[] = [];
    try { notices = await factDeletedNotification(this.rows, params.nFSid, caller.userId); }
    catch { this.logger.warn('[factsheet] Fact owner unavailable; delete notice to the creator suppressed'); }
    const row = await this.writeRow(FACTSHEET_SP.remove, params);
    if (notices.length && Number((row as { msg?: unknown } | undefined)?.msg) === 1) this.publishNotices(caller, notices);
    return row;
  }

  private async writeRow(sp: string, params: Record<string, unknown>): Promise<unknown> {
    const outcome = await this.sp.call(sp, params, 'realtime');
    return outcome.ok === false ? saveFailed(outcome.error) : outcome.cursors[0]?.[0];
  }
}
