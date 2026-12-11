import { BadRequestException, ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { absentId } from '@app/api-kernel';
import { CASE_ACCESS_ADMIN_SQL } from '@app/global/case-access';
import { CASES_LIST_AUDIENCE_SQL, isObjectId, SESSIONS_LIST_ACCESS_SQL } from '@app/permissions';
import { RealtimeSessionAccess, RowQueryDb } from '../../events/realtime-socket-access';
import type { RealtimeUser } from '../../middleware/realtime-auth.middleware';
import { isUuid } from '../utility/safe-path';

const logger = new Logger('SessionAccessGate');

/**
 * HTTP side of the socket session-membership rule. It reuses RealtimeSessionAccess.canSeeSession
 * (RSessionDetail assignment, an ACTIVE TeamRelation row on the session's case, or a global admin; deleted
 * sessions excluded; non-UUID ids and lookup errors refused) instead of repeating its SQL.
 *
 * The token user from the auth middleware (req.user) is wrapped as a verified 'user' socket. A new
 * wrapper and access object per call means the positive-answer cache lives only for this request.
 *
 * Task 20 fix round 2, F1 (owner 2026-12-05 "Yes, refuse those too"): SESSION_ACCESS_SQL needs an active team row.
 * Task 20 fix round 3, F2 (owner 2026-12-05): a request a venue box relays with a person's edge token asks the same
 * text; the any-status form it kept in fix round 2 is gone (the edge-token authenticator also checks that person's
 * current account and case standing on every request, realtime-edge-token.ts).
 */
export async function callerCanSeeSession(
  db: RowQueryDb,
  user: RealtimeUser | undefined,
  nSesid: unknown,
): Promise<boolean> {
  if (!user?.userId) return false;
  const client = { data: { kind: 'user', userId: user.userId, isAdmin: user.isAdmin === true } };
  return new RealtimeSessionAccess(db).canSeeSession(client, nSesid);
}

/**
 * A hearing day never streams this long: a live-status session that started earlier is a leftover nobody
 * ended (the frontend's live rule and the Eclipse route pruner use the same window).
 */
export const LIVE_SESSION_MAX_AGE_HOURS = 18;

/**
 * Which of the sessions in $1 (text[]) are still live: row exists, not soft-deleted, live status ('R', 'A',
 * 'L') and started within the last $2 hours. `dStartDt` is the hearing wall clock, so it is read in the
 * session's own zone (DB zone for legacy rows or an unknown zone name). A missing row simply doesn't come
 * back. Shared by the Eclipse route pruner and the realtimedatabysesid live gate so the two cannot drift.
 */
export const LIVE_SESSIONS_SQL = `
    SELECT r."nSesid"::text AS "nSesid",
           (r."dDelDt" IS NULL
            AND r."cStatus" IN ('R', 'A', 'L')
            AND (r."dStartDt" IS NULL
                 OR (r."dStartDt"::timestamp AT TIME ZONE COALESCE(
                        (SELECT z.name FROM pg_timezone_names z WHERE z.name = r."cTimezone" LIMIT 1),
                        current_setting('TimeZone')))
                    > now() - make_interval(hours => $2::int))) AS "bLive"
      FROM "RSessionMaster" r
     WHERE r."nSesid"::text = ANY($1::text[])`;

/**
 * R3-001: is the session still live under LIVE_SESSIONS_SQL? No row (deleted or unknown session) is not
 * live. A failed lookup answers true so the caller refuses: the live feed is the thing being protected,
 * and the Eclipse pruner treats an unverifiable session the same way (keeps its route).
 */
export async function sessionIsLive(db: RowQueryDb, nSesid: string): Promise<boolean> {
  try {
    const res: any = await db.rowQuery(LIVE_SESSIONS_SQL, [[nSesid], LIVE_SESSION_MAX_AGE_HOURS]);
    if (!res?.success || !Array.isArray(res.data)) return true;
    return res.data.some((row: any) => row?.bLive === true);
  } catch {
    return true;
  }
}

/** The session's case id, or null when there is no such session or the lookup fails. */
export async function caseOfSession(db: RowQueryDb, nSesid: string): Promise<string | null> {
  try {
    const res: any = await db.rowQuery(`SELECT "nCaseid" FROM "RSessionMaster" WHERE "nSesid" = $1 LIMIT 1`, [nSesid]);
    const nCaseid = res?.success ? res.data?.[0]?.nCaseid : null;
    return typeof nCaseid === 'string' ? nCaseid : null;
  } catch {
    return null;
  }
}

/**
 * 403 unless the caller can see every session id given. The empty, null and undefined values the
 * DTOs allow are skipped, but at least one id is required: a request that names no session has no
 * session to check. When `nCaseid` is given, every session must also belong to that case, so a
 * visible session cannot be paired with another case's id (the export prints that case's name).
 */
export async function assertCallerCanSeeSessions(
  db: RowQueryDb,
  user: RealtimeUser | undefined,
  ids: unknown[],
  nCaseid?: unknown,
): Promise<void> {
  const given = ids.filter((id) => id !== undefined && id !== null && id !== '');
  if (!given.length) throw new ForbiddenException('A session is required');
  for (const id of given) {
    if (!(await callerCanSeeSession(db, user, id))) {
      throw new ForbiddenException('You are not permitted to access this session');
    }
    if (nCaseid !== undefined && nCaseid !== null && nCaseid !== '') {
      const actual = await caseOfSession(db, id as string);
      if (!actual || typeof nCaseid !== 'string' || actual.toLowerCase() !== nCaseid.toLowerCase()) {
        throw new ForbiddenException('The session does not belong to this case');
      }
    }
  }
}

/**
 * The session-list form of SESSION_ACCESS_SQL: which of the ids in $1 (uuid[]) user $2 may see. The
 * WHERE clause after the id test is SESSION_ACCESS_SQL's, word for word (session-access-gate.spec.ts
 * checks that), so a list and a single read cannot disagree. Global admins never reach it.
 * Task 20 fix round 2, F1 (owner 2026-12-05 "Yes, refuse those too"): like SESSION_ACCESS_SQL it needs an ACTIVE team
 * row, so it is now the one session-list text of @app/permissions (SESSIONS_LIST_ACCESS_SQL, fix round 1), not a second
 * copy. Its callers (visibleSessionIds: transcript/get_transcripts and the transcript file reads by source path) are not
 * on the edge-token allowlist, so it has no any-status form.
 */
export const SESSIONS_ACCESS_BATCH_SQL = SESSIONS_LIST_ACCESS_SQL;

/**
 * The ids in `ids` (lower-cased) that the token user may see under the socket membership rule, in one
 * query. A global admin sees every UUID given; no user, no UUIDs or a failed lookup gives none.
 */
export async function visibleSessionIds(db: RowQueryDb, user: RealtimeUser | undefined, ids: unknown[]): Promise<Set<string>> {
  const asked = [...new Set(ids.filter(isUuid).map((id) => id.toLowerCase()))];
  if (!user?.userId || !isUuid(user.userId) || !asked.length) return new Set();
  if (user.isAdmin === true) return new Set(asked);
  try {
    const res: any = await db.rowQuery(SESSIONS_ACCESS_BATCH_SQL, [asked, user.userId]);
    if (!res?.success || !Array.isArray(res.data)) return new Set();
    return new Set(res.data.map((row: any) => String(row?.nSesid ?? '').toLowerCase()).filter((id: string) => asked.includes(id)));
  } catch {
    return new Set();
  }
}

/** On the case's team: an ACTIVE row (Task 30 R1: an inactive row is no membership) whose access has not ended. */
export const CASE_MEMBER_SQL = `SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2 AND t."cStatus" = 'A'
 AND NOT public.et_case_access_ended($2, $1) LIMIT 1`;

/**
 * Who may list a case's sessions: an ACTIVE member of its team (TeamRelation, cStatus 'A'), or anyone assigned
 * (RSessionDetail) to one of its sessions that is not deleted; both only while their access to the case has not
 * ended. The second half keeps the legacy RT toolbar working for users assigned to a session without a team row,
 * who can already open that session (SESSION_ACCESS_SQL). Task 20 fix round 2, F1 (owner 2026-12-05 "Yes, refuse
 * those too"): the active test was added, so an inactive team row alone lists nothing (it was any status).
 */
export const CASE_SESSIONS_AUDIENCE_SQL = `SELECT 1
 WHERE EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2 AND t."cStatus" = 'A'
                 AND NOT public.et_case_access_ended($2, $1))
    OR EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = $1 AND r."dDelDt" IS NULL AND d."nUserid" = $2 AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($2, $1))`;

/**
 * Task 30 fix round 2 (N1, controller ruling 2026-12-06): the scope of a case's session list for one caller. A caller
 * with an ACTIVE team row ("bMember") sees the whole list; a caller with none (inactive or removed: inactive = removed)
 * who may still list the case through an assignment sees only the sessions they are assigned to ("aAssigned": not
 * deleted, on a session of the case that is not deleted). Platform admins never reach it.
 */
export const CASE_SESSIONS_SCOPE_SQL = `SELECT EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2 AND t."cStatus" = 'A') AS "bMember",
 COALESCE((SELECT array_agg(DISTINCT d."nSesid"::text) FROM "RSessionDetail" d JOIN "RSessionMaster" r ON r."nSesid" = d."nSesid"
            WHERE r."nCaseid" = $1 AND r."dDelDt" IS NULL AND d."nUserid" = $2 AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE), '{}') AS "aAssigned"`;

/**
 * N1: `rows` (a case's session list) cut to what the caller may see: everything for a platform admin or an active
 * member; otherwise only the rows of sessions the caller is assigned to. A failed look-up keeps nothing.
 */
export async function scopeCaseSessionRows(db: RowQueryDb, user: RealtimeUser | undefined, nCaseid: unknown, rows: unknown): Promise<unknown> {
  if (!Array.isArray(rows)) return rows;
  if (user?.isAdmin === true) return rows;
  if (!user?.userId || !isUuid(user.userId) || !isUuid(nCaseid)) return [];
  try {
    const res: any = await db.rowQuery(CASE_SESSIONS_SCOPE_SQL, [nCaseid, user.userId]);
    const row = res?.success && Array.isArray(res.data) ? res.data[0] : null;
    if (!row) return [];
    if (row.bMember === true) return rows;
    const assigned = new Set((Array.isArray(row.aAssigned) ? row.aAssigned : []).map((id: unknown) => String(id).toLowerCase()));
    return rows.filter((r: any) => assigned.has(String(r?.nSesid ?? '').toLowerCase()));
  } catch {
    return [];
  }
}

/**
 * Task 31 (controller ruling, Task 30 fix round 2 concern 6): CASE_SESSIONS_SCOPE_SQL for many cases, $1 = uuid[] of
 * case ids, $2 = the caller: one row per case { nCaseid, bMember, aAssigned } with the same two tests, `$1` read as c.id.
 */
export const CASES_SESSIONS_SCOPE_SQL = `SELECT c.id::text AS "nCaseid",
 EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = c.id AND t."nUserid" = $2 AND t."cStatus" = 'A') AS "bMember",
 COALESCE((SELECT array_agg(DISTINCT d."nSesid"::text) FROM "RSessionDetail" d JOIN "RSessionMaster" r ON r."nSesid" = d."nSesid"
            WHERE r."nCaseid" = c.id AND r."dDelDt" IS NULL AND d."nUserid" = $2 AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE), '{}') AS "aAssigned"
 FROM unnest($1::uuid[]) AS c(id)`;

/**
 * Task 31 (N1 for session/getSessionsByCaseIds): rows of several cases' session lists (each row carries nCaseid) cut to
 * what the caller may see: a platform admin or an active member of a row's case keeps that case's rows; anyone else
 * keeps only the rows of sessions they are assigned to. A failed look-up keeps nothing.
 */
export async function scopeCasesSessionRows(db: RowQueryDb, user: RealtimeUser | undefined, rows: unknown): Promise<unknown> {
  if (!Array.isArray(rows)) return rows;
  if (user?.isAdmin === true) return rows;
  if (!user?.userId || !isUuid(user.userId)) return [];
  const cases = [...new Set(rows.map((r: any) => String(r?.nCaseid ?? '').toLowerCase()).filter((id) => isUuid(id)))];
  if (!cases.length) return [];
  try {
    const res: any = await db.rowQuery(CASES_SESSIONS_SCOPE_SQL, [cases, user.userId]);
    if (!res?.success || !Array.isArray(res.data)) return [];
    const member = new Set<string>();
    const assigned = new Set<string>();
    for (const row of res.data) {
      const nCaseid = String(row?.nCaseid ?? '').toLowerCase();
      if (row?.bMember === true) member.add(nCaseid);
      for (const id of Array.isArray(row?.aAssigned) ? row.aAssigned : []) assigned.add(`${nCaseid}:${String(id).toLowerCase()}`);
    }
    return rows.filter((r: any) => {
      const nCaseid = String(r?.nCaseid ?? '').toLowerCase();
      return member.has(nCaseid) || assigned.has(`${nCaseid}:${String(r?.nSesid ?? '').toLowerCase()}`);
    });
  } catch {
    return [];
  }
}

/**
 * The case-list form of CASE_SESSIONS_AUDIENCE_SQL: which of the case ids in $1 (uuid[]) user $2 may list. Its
 * two EXISTS tests are CASE_SESSIONS_AUDIENCE_SQL's with `$1` read as `c.id` (session-access-gate.spec.ts checks
 * that), so a batch and a single read cannot disagree. Global admins never reach it. Fix round 2, F1: with the active
 * test it is exactly @app/permissions CASES_LIST_AUDIENCE_SQL (session/caselist's rule since fix round 1), so it IS
 * that text: one active-only case-list rule.
 */
export const CASES_SESSIONS_AUDIENCE_BATCH_SQL = CASES_LIST_AUDIENCE_SQL;

/**
 * session/getSessionsByCaseIds: the case ids in `ids` (lower-cased) whose sessions the token user may list, in one
 * query: callerCanListCaseSessions for many cases. A global admin gets every UUID given; no user, no UUIDs or a
 * failed lookup gives none.
 */
export async function casesCallerCanList(db: RowQueryDb, user: RealtimeUser | undefined, ids: unknown[]): Promise<Set<string>> {
  const asked = [...new Set(ids.filter(isUuid).map((id) => id.toLowerCase()))];
  if (!user?.userId || !isUuid(user.userId) || !asked.length) return new Set();
  if (user.isAdmin === true) return new Set(asked);
  try {
    const res: any = await db.rowQuery(CASES_SESSIONS_AUDIENCE_BATCH_SQL, [asked, user.userId]);
    if (!res?.success || !Array.isArray(res.data)) return new Set();
    return new Set(res.data.map((row: any) => String(row?.nCaseid ?? '').toLowerCase()).filter((id: string) => asked.includes(id)));
  } catch {
    return new Set();
  }
}

/**
 * Task 20 fix round 1 (review I2, owner 2026-12-05 "Yes, refuse inactive"): the ids in `ids` (lower-cased) that the
 * token user may LIST, for session/list, session/todaysessions (sessions) and session/caselist (cases): the rules of
 * visibleSessionIds / casesCallerCanList with an ACTIVE team row required (@app/permissions SESSIONS_LIST_ACCESS_SQL,
 * CASES_LIST_AUDIENCE_SQL; session-list-access.spec.ts pins the one added test). The assignment path and the global
 * admin are as there. No user, no UUIDs or a failed lookup gives none. visibleSessionIds keeps the any-status rule
 * for its other callers (transcript reads); fix round 2, F1: casesCallerCanList (session/getSessionsByCaseIds) now
 * runs the same CASES_LIST_AUDIENCE_SQL.
 */
export async function sessionsCallerMayList(db: RowQueryDb, user: RealtimeUser | undefined, ids: unknown[]): Promise<Set<string>> {
  return listableIds(db, user, ids, SESSIONS_LIST_ACCESS_SQL, 'nSesid');
}

/** session/caselist: see sessionsCallerMayList. */
export async function casesCallerMayList(db: RowQueryDb, user: RealtimeUser | undefined, ids: unknown[]): Promise<Set<string>> {
  return listableIds(db, user, ids, CASES_LIST_AUDIENCE_SQL, 'nCaseid');
}

async function listableIds(db: RowQueryDb, user: RealtimeUser | undefined, ids: unknown[], text: string, key: 'nSesid' | 'nCaseid'): Promise<Set<string>> {
  const asked = [...new Set(ids.filter(isUuid).map((id) => id.toLowerCase()))];
  if (!user?.userId || !isUuid(user.userId) || !asked.length) return new Set();
  if (user.isAdmin === true) return new Set(asked);
  try {
    const res: any = await db.rowQuery(text, [asked, user.userId]);
    if (!res?.success || !Array.isArray(res.data)) return new Set();
    return new Set(res.data.map((row: any) => String(row?.[key] ?? '').toLowerCase()).filter((id: string) => asked.includes(id)));
  } catch {
    return new Set();
  }
}

/** SectionMaster.nCaseid through the row's section (BundleMaster and BundleDetail carry no nCaseid). */
export const CASE_OF_SECTION_SQL = `SELECT s."nCaseid" FROM "SectionMaster" s WHERE s."nSectionid" = $1 LIMIT 1`;
export const CASE_OF_BUNDLE_SQL = `SELECT s."nCaseid" FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundleid" = $1 LIMIT 1`;
export const CASE_OF_BUNDLE_DETAIL_SQL = `SELECT s."nCaseid" FROM "BundleDetail" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundledetailid" = $1 LIMIT 1`;

async function hasRow(db: RowQueryDb, text: string, params: any[]): Promise<boolean> {
  try {
    const res: any = await db.rowQuery(text, params);
    return !!(res?.success && Array.isArray(res.data) && res.data.length);
  } catch {
    return false;
  }
}

/**
 * A case-scoped read: a global admin, or a member of the case (TeamRelation). `nCaseid` is either the
 * case id or a lookup that finds it (only run for non-admins; a missing row or a failed lookup
 * refuses). Fails closed on a missing user and on non-UUID ids.
 */
export async function callerIsOnCase(
  db: RowQueryDb,
  user: RealtimeUser | undefined,
  nCaseid: unknown | (() => Promise<string | null>),
): Promise<boolean> {
  if (!user?.userId || !isUuid(user.userId)) return false;
  if (user.isAdmin === true) return true;
  const id = typeof nCaseid === 'function' ? await nCaseid() : nCaseid;
  if (!isUuid(id)) return false;
  return hasRow(db, CASE_MEMBER_SQL, [id, user.userId]);
}

/** session/getSessionsByCaseId: nCaseid is required (no id means "every case" to the SP), then admin or CASE_SESSIONS_AUDIENCE_SQL. */
export async function callerCanListCaseSessions(db: RowQueryDb, user: RealtimeUser | undefined, nCaseid: unknown): Promise<boolean> {
  if (!user?.userId || !isUuid(user.userId) || !isUuid(nCaseid)) return false;
  if (user.isAdmin === true) return true;
  return hasRow(db, CASE_SESSIONS_AUDIENCE_SQL, [nCaseid, user.userId]);
}

/**
 * One transcript mark ($1 = RIssueDetail.nIDid, the only parameter): its session, its case (the row's own nCaseid, else
 * its session's: legacy rows carry none of their own), its author ("nOwner") and whether the author may still read it
 * ("bOwnerOpen"). That needs all of: the case resolves to something; the author still has a path to it, one of the two
 * this app's session rule accepts (SESSION_ACCESS_SQL, events/realtime-socket-access.ts:66-72: an ACTIVE TeamRelation row
 * for (author, case), as CASE_MEMBER_SQL above reads it (Task 30 R1); or an RSessionDetail row on the mark's session while
 * that session is not deleted); and the access limit's ended test on (author, case) is false. et_case_access_ended
 * alone answers false for a NULL case or a person with no TeamRelation row, so it cannot stand for the path test.
 * No row when there is no such mark.
 */
export const ISSUE_DETAIL_SCOPE_SQL = `SELECT d."nSessionid"::text AS "nSesid", COALESCE(d."nCaseid", r."nCaseid")::text AS "nCaseid",
       d."nUserid"::text AS "nOwner",
       (COALESCE(d."nCaseid", r."nCaseid") IS NOT NULL
        AND (EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = COALESCE(d."nCaseid", r."nCaseid") AND t."nUserid" = d."nUserid" AND t."cStatus" = 'A')
          OR EXISTS (SELECT 1 FROM "RSessionDetail" sd WHERE sd."nSesid" = r."nSesid" AND sd."nUserid" = d."nUserid" AND sd."dDelDt" IS NULL AND sd."bAssigned" IS TRUE AND r."dDelDt" IS NULL))
        AND NOT public.et_case_access_ended(d."nUserid", COALESCE(d."nCaseid", r."nCaseid"))) AS "bOwnerOpen"
  FROM "RIssueDetail" d LEFT JOIN "RSessionMaster" r ON r."nSesid" = d."nSessionid"
 WHERE d."nIDid" = $1 LIMIT 1`;

const NIL_UUID = '00000000-0000-0000-0000-000000000000';
const MARK_REFUSED = 'You are not permitted to read this mark';
const MARK_CHANGE_REFUSED = 'You are not permitted to change this mark';
const MARK_CHECK_FAILED = 'Could not check access to this mark';
const MARK_MOVE_REFUSED = 'You are not permitted to move this mark to another case or session';

/** ISSUE_DETAIL_SCOPE_SQL's row: the mark's session, case, author and whether the author still reaches the case. */
export interface IssueDetailScope { nSesid?: unknown; nCaseid?: unknown; nOwner?: unknown; bOwnerOpen?: unknown }

/** ISSUE_DETAIL_SCOPE_SQL's row for one mark (undefined: no such mark); 500 with fixed text when the look-up fails. */
async function issueDetailScope(db: RowQueryDb, nIDid: string): Promise<IssueDetailScope | undefined> {
  try {
    const res: any = await db.rowQuery(ISSUE_DETAIL_SCOPE_SQL, [nIDid]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    return res.data[0];
  } catch (error) {
    logger.error(`mark access lookup failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException(MARK_CHECK_FAILED);
  }
}

/** The mark's author while ISSUE_DETAIL_SCOPE_SQL says they still reach its case (bOwnerOpen === true, fails closed). */
function isOpenAuthor(scope: IssueDetailScope | undefined, userId: string): boolean {
  const isAuthor = typeof scope?.nOwner === 'string' && scope.nOwner.toLowerCase() === userId.toLowerCase();
  return isAuthor && scope?.bOwnerOpen === true;
}

/**
 * Read gate for one transcript mark by id (issue/getissuedetails, issue/getIssueDetailById). 400 unless nIDid is a
 * UUID other than the nil one: et_realtime_get_issue_details reads a NULL or nil id as "every mark of every case".
 * Then a global admin, or the mark's author while they still have a path to the mark's case and their access to it has
 * not ended (ISSUE_DETAIL_SCOPE_SQL answers both): QFACTs and Quick Marks are visible to their author only
 * (libs/permissions/src/mark-audience.ts; the other RIssueDetail reads return the caller's own marks), so other team
 * members and session users are not readers. 403 otherwise, an
 * unknown mark included, and whenever the look-up does not answer bOwnerOpen === true (fails closed); 500 when the
 * mark itself cannot be looked up. Used by these two routes only.
 */
export async function assertCallerCanReadIssueDetail(db: RowQueryDb, user: RealtimeUser | undefined, nIDid: unknown): Promise<void> {
  if (!isUuid(nIDid) || nIDid === NIL_UUID) throw new BadRequestException('A mark id is required');
  if (!user?.userId || !isUuid(user.userId)) throw new ForbiddenException(MARK_REFUSED);
  if (user.isAdmin === true) return;
  if (isOpenAuthor(await issueDetailScope(db, nIDid), user.userId)) return;
  throw new ForbiddenException(MARK_REFUSED);
}

/**
 * Change gate for one transcript mark by id (Task 19: issue/deleteIssueDetail, issue/update/issuedetail/note), before
 * the SP: et_realtime_handle_issue_detail 'D' deletes and et_realtime_issue_detail_note rewrites the note of whatever
 * RIssueDetail row nIDid names. The read gate's rule (a mark is its author's only, mark-audience.ts): its author while
 * ISSUE_DETAIL_SCOPE_SQL says they still reach the mark's case and their access has not ended, or a platform admin.
 * The handlers pass the token user's id only, so the admin answer is UserMaster.isAdmin (CASE_ACCESS_ADMIN_SQL, the
 * test the download / export / upload gates use), asked only when the caller is not the open author. 400 unless nIDid
 * is a UUID other than the nil one; 403 MARK_CHANGE_REFUSED otherwise, an unknown mark included; 500 when a look-up
 * fails (fixed text, the error is logged only). Answers the mark's scope row (undefined: no such mark, an admin only)
 * for a caller that also checks where the write would put the mark (assertIssueDetailStaysPut).
 */
export async function assertCallerCanChangeIssueDetail(db: RowQueryDb, userId: unknown, nIDid: unknown): Promise<IssueDetailScope | undefined> {
  if (!isUuid(nIDid) || nIDid === NIL_UUID) throw new BadRequestException('A mark id is required');
  if (!isUuid(userId)) throw new ForbiddenException(MARK_CHANGE_REFUSED);
  const scope = await issueDetailScope(db, nIDid);
  if (isOpenAuthor(scope, userId)) return scope;
  let bAdmin: unknown;
  try {
    const res: any = await db.rowQuery(CASE_ACCESS_ADMIN_SQL, [userId]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    bAdmin = res.data[0]?.bAdmin;
  } catch (error) {
    logger.error(`mark admin lookup failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException(MARK_CHECK_FAILED);
  }
  if (bAdmin === true) return scope;
  throw new ForbiddenException(MARK_CHANGE_REFUSED);
}

/**
 * Task 19 fix round 1, issue/updateIssueDetail: et_realtime_handle_issue_detail 'U' sets the mark's nCaseid and
 * nSessionid from the body (and its nUserid to the caller), so after assertCallerCanChangeIssueDetail the write may
 * not move the mark: a body nCaseid, when sent (absentId: the DTO's "no id" values), must be the mark's case and a
 * body nSessionid, when sent, its session (ISSUE_DETAIL_SCOPE_SQL's nCaseid / nSesid, compared without case). 403
 * MARK_MOVE_REFUSED otherwise, admins included (an unknown mark has neither). Values the SP reads as NULL are left as
 * they are.
 */
export function assertIssueDetailStaysPut(scope: IssueDetailScope | undefined, body: { nCaseid?: unknown; nSessionid?: unknown } | undefined): void {
  const same = (sent: unknown, own: unknown) =>
    absentId(sent) || (isUuid(sent) && typeof own === 'string' && sent.toLowerCase() === own.toLowerCase());
  if (!same(body?.nCaseid, scope?.nCaseid) || !same(body?.nSessionid, scope?.nSesid)) throw new ForbiddenException(MARK_MOVE_REFUSED);
}

const MARK_ADD_REFUSED = 'You are not permitted to add a mark to this session';
const MARK_PLACE_REQUIRED = 'A case and a session are required';
const MARK_TARGET_CHECK_FAILED = 'Could not check access to this case';

/**
 * Task 20 Addendum 12, issue/insertIssueDetail ($1 = the caller, $2 = the body's nCaseid, $3 = its nSessionid): one row
 * when $3 is a session of case $2 that is not deleted, no row otherwise (an unknown session, another case's, a deleted
 * one). bPath: the caller is an active member of the case (TeamRelation cStatus 'A', the membership test of
 * CASE_OBJECTS_ACCESS_SQL, @app/permissions case-object-change.ts:36-37) or assigned to the session (RSessionDetail,
 * SESSION_ACCESS_SQL's first path, events/realtime-socket-access.ts:68). bEnded: the access limit's ended test on
 * (caller, case), which answers false for a caller with no TeamRelation row, so it is read only next to bPath. bAdmin:
 * UserMaster.isAdmin, as CASE_ACCESS_ADMIN_SQL (the admin answer of the mark change gate above).
 */
export const MARK_INSERT_TARGET_SQL = `SELECT
  EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true) AS "bAdmin",
  (EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $1::uuid AND t."cStatus" = 'A')
   OR EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE)) AS "bPath",
  public.et_case_access_ended($1::uuid, r."nCaseid") AS "bEnded"
 FROM "RSessionMaster" r
 WHERE r."nSesid" = $3::uuid AND r."nCaseid" = $2::uuid AND r."dDelDt" IS NULL
 LIMIT 1`;

/** Where a mark write puts the mark: the body's nCaseid and nSessionid (lower case). */
export interface MarkPlace { nCaseid: string; nSesid: string }

/**
 * Task 20 Addendum 12 / 14: et_realtime_handle_issue_detail 'I' and 'U' write the body's nCaseid and nSessionid as they
 * are, NULL when absent ('U' so detaches the mark from its case and session). Both are required: 400 unless each is a
 * UUID other than the nil one (the DTO already reads 'null', '0' and '' as absent). No look-up runs before this.
 */
export function markPlaceOf(body: { nCaseid?: unknown; nSessionid?: unknown } | undefined): MarkPlace {
  const nCaseid = body?.nCaseid;
  const nSesid = body?.nSessionid;
  if (!isObjectId(nCaseid) || !isObjectId(nSesid)) throw new BadRequestException(MARK_PLACE_REQUIRED);
  return { nCaseid: nCaseid.toLowerCase(), nSesid: nSesid.toLowerCase() };
}

/**
 * Task 20 Addendum 12, issue/insertIssueDetail, before the SP: the new mark's session must be a live (not deleted)
 * session of its case, admins included (a data rule); then a platform admin, or a caller with a path to it
 * (MARK_INSERT_TARGET_SQL bPath) whose access to the case has not ended. 403 MARK_ADD_REFUSED otherwise, the
 * caller's id not a UUID included; 500 with fixed text when the look-up fails (the error is logged only).
 */
export async function assertCallerCanAddIssueDetail(db: RowQueryDb, userId: unknown, place: MarkPlace): Promise<void> {
  if (!isUuid(userId)) throw new ForbiddenException(MARK_ADD_REFUSED);
  let row: { bAdmin?: unknown; bPath?: unknown; bEnded?: unknown } | undefined;
  try {
    const res: any = await db.rowQuery(MARK_INSERT_TARGET_SQL, [userId, place.nCaseid, place.nSesid]);
    if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
    row = res.data[0];
  } catch (error) {
    logger.error(`mark target lookup failed: ${(error as Error)?.message ?? error}`);
    throw new InternalServerErrorException(MARK_TARGET_CHECK_FAILED);
  }
  if (row?.bAdmin === true) return;
  if (row?.bPath === true && row?.bEnded === false) return;
  throw new ForbiddenException(MARK_ADD_REFUSED);
}

/** The case a section / bundle / bundle file belongs to; null for a non-UUID id, no row or a failed lookup. */
export async function caseOf(db: RowQueryDb, text: string, id: unknown): Promise<string | null> {
  if (!isUuid(id)) return null;
  try {
    const res: any = await db.rowQuery(text, [id]);
    const nCaseid = res?.success ? res.data?.[0]?.nCaseid : null;
    return typeof nCaseid === 'string' ? nCaseid : null;
  } catch {
    return null;
  }
}
