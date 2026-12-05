/**
 * The audience of one Fact: QFACTs are author-only; Full FACTs retain owner/shared/task-assignee access.
 * The Full FACT bCanView rule of public.et_fact_permissions, as of
 * assets/sql-migrations/2026-09-23_sec_fact_view_task_assignee: the fact's owner, an FMShared recipient, or an
 * assignee (TaskShared) of a task (TaskMaster, so not a deleted one) on the fact's case that is linked to the fact
 * (FMTasks) and who is still an active member of that case (TeamRelation cStatus 'A'; removing a member leaves their
 * TaskShared rows behind). No admin / case-role bypass: the SP dropped it on 2026-07-07 (marks private by default).
 *
 * Defined once here (plan Phase 10): the comment broadcast of @app/rt-features/comments names the viewers
 * (FACT_VIEWERS_SQL, the inverse of the rule), socket-app admits a socket to a fact's room with the same rule for one
 * user (FACT_VIEW_SQL). Moved from apps/coreapi/src/services/comments/fact-viewers.ts and
 * apps/socket-app/src/events/socket-room-access.ts, SQL text unchanged. Storage is reached through the ROW_QUERY port.
 */
import { isUuidText, RowQuery } from '@app/api-kernel';
import { CASE_OBJECTS_ACCESS_SQL, CaseObjectAccessRow, caseObjectsVerdict } from './case-object-change';
import { FACT_OWNER_SESSION_ASSIGNED_SQL } from './case-membership';

/** Everyone who may view one fact ($1 nFSid): one row per user id. */
export const FACT_VIEWERS_SQL = `SELECT f."nUserid"::text AS "nUserid" FROM "FactMaster" f WHERE f."nFSid" = $1
UNION
SELECT s."nUserid"::text FROM "FMShared" s JOIN "FactMaster" f ON f."nFSid"=s."nFSid" WHERE s."nFSid" = $1 AND f."cFType" IS DISTINCT FROM 'QF'
UNION
SELECT ts."nUserid"::text FROM "FMTasks" fmt
  JOIN "FactMaster" f ON f."nFSid" = fmt."nFSid"
  JOIN "TaskMaster" tm ON tm."nTaskid" = fmt."nTaskid" AND tm."nCaseid" = f."nCaseid"
  JOIN "TaskShared" ts ON ts."nTaskid" = tm."nTaskid"
  JOIN "TeamRelation" tr ON tr."nCaseid" = tm."nCaseid" AND tr."nUserid" = ts."nUserid" AND tr."cStatus" = 'A'
 WHERE fmt."nFSid" = $1 AND f."cFType" IS DISTINCT FROM 'QF'`;

/** Whether one user may view one fact ($1 nFSid, $2 nUserid): a row when they may, none otherwise. */
export const FACT_VIEW_SQL = `SELECT 1 FROM "FactMaster" f
 WHERE f."nFSid" = $1
   AND (f."nUserid" = $2
     OR (f."cFType" IS DISTINCT FROM 'QF' AND (EXISTS (SELECT 1 FROM "FMShared" s WHERE s."nFSid" = f."nFSid" AND s."nUserid" = $2)
     OR EXISTS (SELECT 1 FROM "FMTasks" fmt
                  JOIN "TaskMaster" tm ON tm."nTaskid" = fmt."nTaskid"
                  JOIN "TaskShared" ts ON ts."nTaskid" = tm."nTaskid"
                  JOIN "TeamRelation" tr ON tr."nCaseid" = tm."nCaseid" AND tr."nUserid" = ts."nUserid" AND tr."cStatus" = 'A'
                 WHERE fmt."nFSid" = f."nFSid" AND tm."nCaseid" = f."nCaseid" AND ts."nUserid" = $2))))
 LIMIT 1`;

/**
 * Everyone who may view fact `nFSid`, once each (ids compared case-insensitively, the first spelling kept), the
 * author among them; [] without a read for an id that is not a uuid. A failed read throws as the port does: the
 * caller decides whether "unknown" is "nobody" (the comment broadcast still reaches the fact's room without it).
 */
export async function factViewers(db: RowQuery, nFSid: unknown): Promise<string[]> {
  if (!isUuidText(nFSid)) return [];
  const rows = await db.rows<{ nUserid?: unknown }>(FACT_VIEWERS_SQL, [nFSid.toLowerCase()]);
  const seen = new Set<string>();
  const viewers: string[] = [];
  for (const row of rows) {
    const id = typeof row?.nUserid === 'string' ? row.nUserid.trim() : '';
    if (!id || seen.has(id.toLowerCase())) continue;
    seen.add(id.toLowerCase());
    viewers.push(id);
  }
  return viewers;
}

/** factTeamRead's answer: may read; the fact's case ('' when none / unknown); refused because the access limit passed. */
export interface FactTeamReadVerdict {
  readonly ok: boolean;
  readonly nCaseid: string;
  readonly ended: boolean;
}

/**
 * Task 24 fix round 1 (I2 / C1, controller ruling): the team part of the FACT read rule the owner approved in Task 20
 * fix round 3 B2 ("team only", plus the own-work exception and the access limit following the switch), the rule
 * @app/global assertCanReadFactAsTeam applies to the HTTP FACT reads, for one person over the ROW_QUERY port with the
 * SAME texts: CASE_OBJECTS_ACCESS_SQL.fact (platform admin, or an active member of the fact's case; caseObjectsVerdict
 * without the ended test), else FACT_OWNER_SESSION_ASSIGNED_SQL (the fact's owner assigned to a session of its case);
 * then, for a non-admin and only while `enforced` (CASE_ACCESS_ENFORCE, read by the host), the access limit (bEnded,
 * public.et_case_access_ended). The view rule (FACT_VIEW_SQL / FACT_VIEWERS_SQL) is the caller's, checked first.
 * A failed read throws as the port does; ids that are not uuids are a refusal without a read.
 */
export async function factTeamRead(db: RowQuery, nFSid: unknown, userId: unknown, enforced: boolean): Promise<FactTeamReadVerdict> {
  if (!isUuidText(nFSid) || !isUuidText(userId)) return { ok: false, nCaseid: '', ended: false };
  const id = nFSid.toLowerCase();
  const rows = await db.rows<CaseObjectAccessRow>(CASE_OBJECTS_ACCESS_SQL.fact, [userId, [id]]);
  const row = rows[0];
  const nCaseid = isUuidText(row?.nCaseid) ? row.nCaseid.toLowerCase() : '';
  const verdict = caseObjectsVerdict(rows, [id], { refuseEnded: false });
  if (verdict.allowed && verdict.isAdmin) return { ok: true, nCaseid, ended: false };
  if (!nCaseid) return { ok: false, nCaseid: '', ended: false };
  let team = verdict.allowed;
  if (!team) {
    const owner = await db.rows<{ bOwnerAssigned?: unknown }>(FACT_OWNER_SESSION_ASSIGNED_SQL, [userId, id]);
    team = owner[0]?.bOwnerAssigned === true;
  }
  if (!team) return { ok: false, nCaseid, ended: false };
  if (enforced && row?.bEnded === true) return { ok: false, nCaseid, ended: true };
  return { ok: true, nCaseid, ended: false };
}

/**
 * The people among `userIds` who may read fact `nFSid` under factTeamRead (the comment fan-out to U rooms, C1), in the
 * order given, once each. Fails closed per person: one whose look-up throws is left out and counted in `failed`.
 */
export async function factTeamReaders(db: RowQuery, nFSid: unknown, userIds: readonly unknown[], enforced: boolean): Promise<{ readers: string[]; failed: number }> {
  const out = { readers: [] as string[], failed: 0 };
  if (!isUuidText(nFSid)) return out;
  const seen = new Set<string>();
  for (const user of userIds) {
    if (!isUuidText(user) || seen.has(user.toLowerCase())) continue;
    seen.add(user.toLowerCase());
    try {
      if ((await factTeamRead(db, nFSid, user, enforced)).ok) out.readers.push(user);
    } catch {
      out.failed++;
    }
  }
  return out;
}

/** Whether `userId` may view fact `nFSid` (FACT_VIEW_SQL); false without a read when either is not a uuid. */
export async function userMayViewFact(db: RowQuery, nFSid: unknown, userId: unknown): Promise<boolean> {
  if (!isUuidText(nFSid) || !isUuidText(userId)) return false;
  const rows = await db.rows(FACT_VIEW_SQL, [nFSid.toLowerCase(), userId]);
  return rows.length > 0;
}
