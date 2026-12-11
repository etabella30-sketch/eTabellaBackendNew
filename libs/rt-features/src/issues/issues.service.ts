/**
 * The live executor of the issue and claim routes the box relays, the one implementation realtime-server now serves
 * (plan Phase 9): the same SPs, schemas and parameter shapes IssueService built (2026-10-06), with the actor from the
 * verified Caller (R4): `nUserid` where the SP reads the actor there, `nMasterid` where it reads it there, never a
 * value from the request. The list applies the team rule as defence in depth behind the SP's own team filter (D3,
 * the 2026-10-06 claim-list migrations): an issue whose creator is outside the caller's teams on the case never
 * leaves; the Unassigned seed issue (no creator) and the claims cursor pass as the SP answers them. Creator names
 * are added only for creator IDs on these authorised rows. A failed team lookup is the list's failure row, never
 * an unfiltered list. Not bound on the box.
 */
import { Inject, Injectable, Logger } from '@nestjs/common';
import {
  absentId,
  Caller,
  DomainError,
  isDomainError,
  isRefusedUnassignedYellowChange,
  isReservedUnassignedColor,
  RESERVED_UNASSIGNED_COLOR_MESSAGE,
  ROW_QUERY,
  RowQuery,
  SP_EXECUTOR,
  SpExecutor,
  SpOutcome,
} from '@app/api-kernel';
import {
  CASE_OBJECTS_ACCESS_SQL,
  CaseObjectAccessRow,
  CaseObjectsVerdict,
  caseObjectsVerdict,
  isObjectId,
  isUuidText,
  keepSameTeamUsers,
  objectIdList,
  outsideCallerTeams,
  TEAM_SCOPE_LOOKUP_FAILED,
} from '@app/permissions';

import type {
  ClaimUpdateFields,
  IssueCategoryFields,
  IssueDeleteFields,
  IssueFields,
  IssueListFields,
  QFactClaimSequenceFields,
  QFactSequenceFields,
} from './dto/issues.dto';
import type { IssuesOperations } from './issues.operations';

export const ISSUES_SP = Object.freeze({
  list: 'realtime_issuelist_group',
  issue: 'realtime_handle_issue_master',
  remove: 'realtime_handle_issue_delete',
  category: 'realtime_handle_issue_category',
  qfactSequence: 'realtime_handle_qfact_secquence',
  qfactClaimSequence: 'realtime_handle_qfact_claim_secquence',
  updateClaim: 'realtime_handle_update_claim',
});

export const ISSUES_FAILED = Object.freeze({
  list: 'Failed to fetch issue list',
  issue: 'Failed to handle issue',
  remove: 'Failed to handle issue',
  removeMany: 'Failed to delete issue',
  category: 'Failed to handle issue category',
  qfactSequence: 'Failed to update qfact sequence',
  qfactClaimSequence: 'Failed to update qfact claim sequence',
  updateClaim: 'Failed to update issue category',
});

/**
 * Task 19: the answers of the change gate (assertCanChange) that runs before the deletes, the issue update and the
 * claim update, and of the issue update's same-case rule (fix round 1). Fixed
 * texts: a refusal or a failed look-up never carries the database's own text.
 */
export const ISSUES_CHANGE_TEXT = Object.freeze({
  issueRequired: 'An issue id is required',
  issuesRequired: 'Issue ids are required',
  issueRefused: 'You are not permitted to delete this issue',
  issuesRefused: 'You are not permitted to delete these issues',
  issueChangeRefused: 'You are not permitted to change this issue',
  issueMoveRefused: 'You are not permitted to move this issue to another case',
  claimRequired: 'A claim id is required',
  claimRefused: 'You are not permitted to change this claim',
  checkFailed: 'Could not check access to this case',
  // Task 20: the insert branches, and the ids an issue update must name (Addendum 14).
  caseRequired: 'A case id is required',
  issueCreateRefused: 'You are not permitted to add an issue to this case',
  claimCreateRefused: 'You are not permitted to add a claim to this case',
  // Finding S3 (2026-12-11): the QFact order lists name only issues / claims of the body's case.
  qfactIssueIdRequired: 'Each issue needs a valid id',
  qfactClaimIdRequired: 'Each claim needs a valid id',
  qfactIssuesRefused: 'You can only order issues of this case',
  qfactClaimsRefused: 'You can only order claims of this case',
});

/** Names for creator IDs already exposed by the authorised Claims & Issues cursors. No roster is returned. */
export const ISSUE_CREATOR_NAMES_SQL = `SELECT "nUserid"::text AS "nUserid",
 NULLIF(btrim(concat_ws(' ', NULLIF(btrim("cFname"), ''), NULLIF(btrim("cLname"), ''))), '') AS "cCreateby"
 FROM public."UserMaster" WHERE "nUserid" = ANY($1::uuid[])`;

/**
 * The request's fields with the caller as the actor under BOTH identity keys (R4): each SP reads one of them (nUserid
 * for the issue master, the category and the sequences; nMasterid for the deletes), and a client value under the
 * other must never reach it either.
 */
/** The stored colour of the issue / claim an update names (the Unassigned-yellow rule keeps an existing colour). */
export const ISSUE_STORED_COLOR_SQL = `SELECT "cColor" FROM public."RIssueMaster" WHERE "nIid" = $1::uuid`;
export const CLAIM_STORED_COLOR_SQL = `SELECT "cColor" FROM public."IssueCategory" WHERE "nICid" = $1::uuid`;

export function withActor(caller: Caller, body: object): Record<string, unknown> {
  return { ...body, nUserid: caller.userId, nMasterid: caller.userId };
}

/**
 * Task 20: the case and claim an issue insert or update writes (et_realtime_handle_issue_master stores them as sent,
 * NULL when absent), lower-cased. 'invalid' unless each is a UUID other than the nil one; the case is checked first.
 */
function requiredIssuePlace(body: IssueFields | undefined): { nCaseid: string; nICid: string } {
  if (!isObjectId(body?.nCaseid)) throw new DomainError('invalid', ISSUES_CHANGE_TEXT.caseRequired);
  if (!isObjectId(body?.nICid)) throw new DomainError('invalid', ISSUES_CHANGE_TEXT.claimRequired);
  return { nCaseid: body.nCaseid.toLowerCase(), nICid: body.nICid.toLowerCase() };
}

/** The hosts' failure row. */
export const issuesFailure = (value: string, error: unknown): { msg: -1; value: string; error: unknown } => ({ msg: -1, value, error });

/** An issue row of the list's second cursor, as far as the team rule reads it. */
interface IssueRow extends Record<string, unknown> {
  readonly nUserid?: string | null;
  readonly cCreateby?: string | null;
}

@Injectable()
export class IssuesService implements IssuesOperations {
  private readonly logger = new Logger(IssuesService.name);

  constructor(
    @Inject(SP_EXECUTOR) private readonly sp: SpExecutor,
    @Inject(ROW_QUERY) private readonly rows: RowQuery,
  ) {}

  async list(caller: Caller, query: IssueListFields): Promise<unknown> {
    const outcome = await this.sp.call(ISSUES_SP.list, { ...query, nUserid: caller.userId, nMasterid: caller.userId, ref: 2 });
    // Equality on the discriminant: the repo compiles without strictNullChecks, where `!outcome.ok` does not narrow.
    if (outcome.ok === false) return issuesFailure(ISSUES_FAILED.list, outcome.error);
    const cursors = outcome.cursors;
    const issues = (cursors[1] ?? []) as readonly IssueRow[];
    const creators = issues.map((row) => row?.nUserid).filter((id): id is string => typeof id === 'string' && id.length > 0);
    let visible = cursors;
    if (creators.length) {
      try {
        const outside = await outsideCallerTeams(this.rows, typeof query.nCaseid === 'string' ? query.nCaseid : null, caller.userId, creators);
        if (outside.size) {
          // keepSameTeamUsers drops a row without an id; the seed issue has none and stays, so it is filtered apart.
          const kept = issues.filter((row) => !row?.nUserid || keepSameTeamUsers([row], outside, caller.userId).length > 0);
          visible = [cursors[0] ?? [], kept, ...cursors.slice(2)];
        }
      } catch (error) {
        if (!isDomainError(error)) throw error;
        return issuesFailure(ISSUES_FAILED.list, TEAM_SCOPE_LOOKUP_FAILED);
      }
    }
    try {
      return await this.withCreatorNames(visible);
    } catch {
      // Display names are optional metadata. The team-filtered IDs, rights and
      // records remain usable if this lookup fails; the UI shows Creator unavailable.
      return visible;
    }
  }

  /** Preserve IDs, order, permissions, system rows and the two-cursor contract. Missing historical identities stay missing. */
  private async withCreatorNames(cursors: readonly (readonly unknown[])[]): Promise<readonly (readonly unknown[])[]> {
    const rows = [...(cursors[0] ?? []), ...(cursors[1] ?? [])] as readonly IssueRow[];
    const missing = rows.filter(row => row && isUuidText(row.nUserid)
      && !(typeof row.cCreateby === 'string' && row.cCreateby.trim()));
    const ids = [...new Set(missing.map(row => row.nUserid.toLowerCase()))];
    if (!ids.length) return cursors;
    const names = await this.rows.rows<IssueRow>(ISSUE_CREATOR_NAMES_SQL, [ids]);
    const requested = new Set(ids);
    const byId = new Map(names.filter(row => row && isUuidText(row.nUserid) && requested.has(row.nUserid.toLowerCase())
      && typeof row.cCreateby === 'string' && row.cCreateby.trim()).map(row => [row.nUserid.toLowerCase(), row.cCreateby.trim()]));
    return cursors.map((cursor, index) => index > 1 ? cursor : cursor.map((value) => {
      const row = value as IssueRow;
      if (!row || typeof row.nUserid !== 'string' || (typeof row.cCreateby === 'string' && row.cCreateby.trim())) return value;
      const name = byId.get(row.nUserid.toLowerCase());
      return name ? { ...row, cCreateby: name } : value;
    }));
  }

  /**
   * Task 20: 'I' inserts an RIssueMaster row under the body's nCaseid and nICid, whatever case they are. Both ids are
   * required ('invalid' before any look-up); the claim's case is resolved on the server and the Caller must be allowed
   * on it (assertCanChange: a platform admin or an active member whose access has not ended; an edge caller's case list
   * on top), and it must be the body's case, admins included (a data rule): 'forbidden' otherwise.
   */
  async insert(caller: Caller, body: IssueFields): Promise<unknown> {
    const { nCaseid, nICid } = requiredIssuePlace(body);
    const verdict = await this.assertCanChange(caller, 'claim', [nICid], ISSUES_CHANGE_TEXT.issueCreateRefused);
    if (verdict.cases.length !== 1 || verdict.cases[0] !== nCaseid) throw new DomainError('forbidden', ISSUES_CHANGE_TEXT.issueCreateRefused);
    return this.firstCursor(ISSUES_SP.issue, { ...withActor(caller, body), cPermission: 'I' }, ISSUES_FAILED.issue);
  }

  /**
   * 'U' sets the issue's nICid and nCaseid from the body by nIid alone, so (Task 19 fix round 1) it is gated like the
   * deletes, and the issue stays in its case: without that a member of case B could move an issue of case A into B
   * and then pass the delete gate. The gate runs before the stored colour is read (a stranger learns nothing). Task 20
   * Addendum 14: an absent nCaseid / nICid would be written as NULL (the issue detached from its case or claim; every
   * stored issue has a claim and every 3.0 caller sends both), so both are required, 'invalid' before any look-up.
   */
  async update(caller: Caller, body: IssueFields): Promise<unknown> {
    if (!isObjectId(body?.nIid)) throw new DomainError('invalid', ISSUES_CHANGE_TEXT.issueRequired);
    requiredIssuePlace(body);
    const verdict = await this.assertCanChange(caller, 'issue', [body.nIid.toLowerCase()], ISSUES_CHANGE_TEXT.issueChangeRefused);
    await this.assertIssueStaysInCase(caller, verdict.cases[0] ?? null, body);
    if (await this.yellowChangeRefused(ISSUE_STORED_COLOR_SQL, body.nIid, body.cColor, body.cIName)) {
      return issuesFailure(RESERVED_UNASSIGNED_COLOR_MESSAGE, 'reserved colour');
    }
    return this.firstCursor(ISSUES_SP.issue, { ...withActor(caller, body), cPermission: 'U' }, ISSUES_FAILED.issue);
  }

  /** SD deletes the issue nIid, its mark links and the facts left with no issue, whatever case it is in: gated first. */
  async remove(caller: Caller, body: IssueDeleteFields): Promise<unknown> {
    if (!isObjectId(body?.nIid)) throw new DomainError('invalid', ISSUES_CHANGE_TEXT.issueRequired);
    await this.assertCanChange(caller, 'issue', [body.nIid.toLowerCase()], ISSUES_CHANGE_TEXT.issueRefused);
    return this.firstCursor(ISSUES_SP.remove, { ...withActor(caller, body), cPermission: 'SD' }, ISSUES_FAILED.remove, 'realtime');
  }

  /**
   * MD deletes every issue in jIids the same way. Every id must pass the gate: one refused id refuses the request. An
   * empty list is malformed too: MD still runs its orphan clean-ups then.
   */
  async removeMany(caller: Caller, body: IssueDeleteFields): Promise<unknown> {
    const ids = objectIdList(body?.jIids);
    if (!ids) throw new DomainError('invalid', ISSUES_CHANGE_TEXT.issuesRequired);
    await this.assertCanChange(caller, 'issue', ids, ISSUES_CHANGE_TEXT.issuesRefused);
    return this.firstCursor(ISSUES_SP.remove, { ...withActor(caller, body), cPermission: 'MD' }, ISSUES_FAILED.removeMany, 'realtime');
  }

  /**
   * Task 20: 'I' inserts an IssueCategory row under the body's nCaseid, whatever case it is. The id is required
   * ('invalid' before any look-up); the case must exist and the Caller be allowed on it (assertCanChange, kind 'case'),
   * admins included for the existence: 'forbidden' otherwise.
   */
  async insertCategory(caller: Caller, body: IssueCategoryFields): Promise<unknown> {
    if (!isObjectId(body?.nCaseid)) throw new DomainError('invalid', ISSUES_CHANGE_TEXT.caseRequired);
    const nCaseid = body.nCaseid.toLowerCase();
    const verdict = await this.assertCanChange(caller, 'case', [nCaseid], ISSUES_CHANGE_TEXT.claimCreateRefused);
    if (verdict.cases.length !== 1 || verdict.cases[0] !== nCaseid) throw new DomainError('forbidden', ISSUES_CHANGE_TEXT.claimCreateRefused);
    return this.firstCursor(ISSUES_SP.category, { ...withActor(caller, body), cICtype: 'I' }, ISSUES_FAILED.category);
  }

  /** Finding S3: the caller's own QFact issue order, for issues of the body's case only (see assertQFactListInCase). */
  async qfactSequence(caller: Caller, body: QFactSequenceFields): Promise<unknown> {
    await this.assertQFactListInCase(caller, 'issue', body?.nCaseid, body?.jIssues, 'nIid');
    return this.qfactWrite(ISSUES_SP.qfactSequence, withActor(caller, body), ISSUES_FAILED.qfactSequence);
  }

  /** Finding S3: the caller's own QFact claim order, for claims of the body's case only. */
  async qfactClaimSequence(caller: Caller, body: QFactClaimSequenceFields): Promise<unknown> {
    await this.assertQFactListInCase(caller, 'claim', body?.nCaseid, body?.jClaims, 'nICid');
    return this.qfactWrite(ISSUES_SP.qfactClaimSequence, withActor(caller, body), ISSUES_FAILED.qfactClaimSequence);
  }

  /**
   * Finding S3 (owner 2026-12-11): the QFact order SPs store a row per id for the caller whatever case the id is in,
   * and the route's case check reads only the body's nCaseid. So, before the SP: the case and every id must be an
   * object id ('invalid', 400), and every issue / claim (resolved on the server, CASE_OBJECTS_ACCESS_SQL) must be one
   * of that case ('forbidden', 403; admins too: a data rule, not a permission, as assertIssueStaysInCase). Membership
   * stays the route's own rule (CaseAccessSessionRoute 'case': a session assignee keeps QFact Save), so it is not read
   * here. An empty list needs no look-up. A failed look-up is 'unavailable' (caseObjectRows).
   */
  private async assertQFactListInCase(caller: Caller, kind: 'issue' | 'claim', nCaseid: unknown, items: unknown, key: 'nIid' | 'nICid'): Promise<void> {
    const text = kind === 'issue'
      ? { id: ISSUES_CHANGE_TEXT.qfactIssueIdRequired, refused: ISSUES_CHANGE_TEXT.qfactIssuesRefused }
      : { id: ISSUES_CHANGE_TEXT.qfactClaimIdRequired, refused: ISSUES_CHANGE_TEXT.qfactClaimsRefused };
    if (!isObjectId(nCaseid)) throw new DomainError('invalid', ISSUES_CHANGE_TEXT.caseRequired);
    if (items !== undefined && items !== null && !Array.isArray(items)) throw new DomainError('invalid', text.id);
    const ids = new Set<string>();
    for (const item of (items ?? []) as readonly unknown[]) {
      const id = (item as Record<string, unknown> | null)?.[key];
      if (!isObjectId(id)) throw new DomainError('invalid', text.id);
      ids.add(id.toLowerCase());
    }
    if (!ids.size) return;
    const asked = [...ids];
    const rows = await this.caseObjectRows(caller, kind, asked);
    const caseOf = new Map<string, string | null>();
    for (const row of rows) {
      if (typeof row?.nRefid === 'string') caseOf.set(row.nRefid.toLowerCase(), typeof row.nCaseid === 'string' ? row.nCaseid.toLowerCase() : null);
    }
    const kase = nCaseid.toLowerCase();
    if (!asked.every((id) => caseOf.get(id) === kase)) throw new DomainError('forbidden', text.refused);
  }

  /**
   * Finding S3: a QFact order write answers its SP's first cursor, or the fixed sentence: the SP's own error row
   * (SQLERRM: table and constraint names) and a failed call are logged and never reach the client.
   */
  private async qfactWrite(sp: string, params: Record<string, unknown>, failed: string): Promise<unknown> {
    const outcome: SpOutcome<unknown> = await this.sp.call(sp, params, 'realtime');
    if (outcome.ok === false) {
      this.logger.error(`${sp} failed: ${String(outcome.error)}`);
      return { msg: -1, value: failed };
    }
    const cursor = outcome.cursors[0];
    const first = Array.isArray(cursor) ? (cursor[0] as Record<string, unknown> | undefined) : undefined;
    if (Number(first?.msg) === -1) {
      this.logger.error(`${sp} answered an error: ${String(first?.value)}`);
      return [{ msg: -1, value: failed }];
    }
    return cursor;
  }

  /**
   * Renames / recolours the claim nICid (and makes the caller its nUserid) whatever case it is in: the id check and
   * the gate first (fix round 1: before the stored colour is read, so a stranger learns nothing about a foreign
   * claim), then the Unassigned-yellow answer, then the SP.
   */
  async updateClaim(caller: Caller, body: ClaimUpdateFields): Promise<unknown> {
    if (!isObjectId(body?.nICid)) throw new DomainError('invalid', ISSUES_CHANGE_TEXT.claimRequired);
    await this.assertCanChange(caller, 'claim', [body.nICid.toLowerCase()], ISSUES_CHANGE_TEXT.claimRefused);
    if (await this.yellowChangeRefused(CLAIM_STORED_COLOR_SQL, body.nICid, body.cColor, body.cCategory)) {
      return issuesFailure(RESERVED_UNASSIGNED_COLOR_MESSAGE, 'reserved colour');
    }
    const outcome = await this.sp.call(ISSUES_SP.updateClaim, withActor(caller, body), 'realtime');
    return outcome.ok === false ? issuesFailure(ISSUES_FAILED.updateClaim, outcome.error) : outcome.cursors[0]?.[0];
  }

  /**
   * Task 19 change gate, run before the SP: the case of every object in `ids` (lower-case object ids) is resolved on
   * the server (CASE_OBJECTS_ACCESS_SQL, @app/permissions case-object-change.ts) and the Caller, never a body id, must
   * be a platform admin (the Caller's own flag: the session's `a` flag on the cloud, never for an edge token) or an
   * active member (TeamRelation cStatus 'A') of each of those cases whose access has not ended (realtime-server refuses
   * an ended member always, as its CASE_MEMBER_SQL does); an edge caller's case list is a ceiling on top. The plan's
   * minimum rule: no guarded write route for issues or claims exists to copy. A missing row, an object with no case,
   * one refused id: 'forbidden' (403). A failed look-up: 'unavailable' (503), logged, never answered with its text.
   */
  private async assertCanChange(caller: Caller, kind: 'case' | 'issue' | 'claim', ids: string[], refused: string): Promise<CaseObjectsVerdict> {
    if (!isObjectId(caller?.userId)) throw new DomainError('forbidden', refused);
    const rows = await this.caseObjectRows(caller, kind, ids);
    const verdict = caseObjectsVerdict(rows, ids, { isAdmin: caller.isPlatformAdmin === true, caseScope: caller.caseScope, refuseEnded: true });
    if (!verdict.allowed) throw new DomainError('forbidden', refused);
    return verdict;
  }

  /**
   * Task 19 fix round 1: an issue update may not move the issue to another case. `nCaseid` is the issue's case as the
   * gate resolved it (null: none, only an admin gets here then). A body nCaseid, when sent (absentId: the DTO's "no
   * id" values), must be that case; a body nICid, when sent, must be a claim stored under that case (resolved on the
   * server). Otherwise 'forbidden', admins included: the target is a data rule, not a permission.
   */
  private async assertIssueStaysInCase(caller: Caller, nCaseid: string | null, body: IssueFields): Promise<void> {
    const sameCase = (value: unknown) => nCaseid !== null && isUuidText(value) && value.toLowerCase() === nCaseid;
    const refused = () => new DomainError('forbidden', ISSUES_CHANGE_TEXT.issueMoveRefused);
    if (!absentId(body?.nCaseid) && !sameCase(body.nCaseid)) throw refused();
    if (absentId(body?.nICid)) return;
    if (!isUuidText(body.nICid)) throw refused();
    const nICid = body.nICid.toLowerCase();
    const rows = await this.caseObjectRows(caller, 'claim', [nICid]);
    const claim = rows.find((row) => typeof row?.nRefid === 'string' && row.nRefid.toLowerCase() === nICid);
    if (!sameCase(claim?.nCaseid)) throw refused();
  }

  /** CASE_OBJECTS_ACCESS_SQL[kind] for the Caller; a failed look-up is 'unavailable' (logged, never its text). */
  private async caseObjectRows(caller: Caller, kind: 'case' | 'issue' | 'claim', ids: string[]): Promise<readonly CaseObjectAccessRow[]> {
    try {
      return await this.rows.rows<CaseObjectAccessRow>(CASE_OBJECTS_ACCESS_SQL[kind], [caller.userId, ids]);
    } catch (error) {
      const why = isDomainError(error) ? String(error.detail?.error ?? error.message) : String((error as Error)?.message ?? error);
      this.logger.error(`${kind} access look-up failed: ${why}`);
      throw new DomainError('unavailable', ISSUES_CHANGE_TEXT.checkFailed);
    }
  }

  /** An update into the Unassigned yellow (see isRefusedUnassignedYellowChange): only a reserved new colour costs a
   *  read of the stored one; a failed read lets the update through. */
  private async yellowChangeRefused(sql: string, id: unknown, color: unknown, name: unknown): Promise<boolean> {
    if (!id || !isReservedUnassignedColor(color)) return false;
    let stored: unknown;
    try {
      const rows = await this.rows.rows<{ cColor?: string | null }>(sql, [id]);
      stored = rows.length ? (rows[0]?.cColor ?? null) : undefined;
    } catch {
      stored = undefined;
    }
    return isRefusedUnassignedYellowChange(color, stored, name);
  }

  /** The SP's first cursor (the host answered `res.data[0]`), or the failure row. */
  private async firstCursor(sp: string, params: Record<string, unknown>, failed: string, schema?: 'realtime'): Promise<unknown> {
    const outcome: SpOutcome<unknown> = schema ? await this.sp.call(sp, params, schema) : await this.sp.call(sp, params);
    return outcome.ok === false ? issuesFailure(failed, outcome.error) : outcome.cursors[0];
  }
}
