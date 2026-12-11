/*
 * Task 20 fix round 2 (F1), test-only: the `-spec.ts` name keeps this file out of the app build (tsconfig.app.json
 * excludes **\/*spec.ts) and out of jest's run list (testRegex `.spec.ts`). It is a stand-in for PostgreSQL that
 * ANSWERS realtime-server's session rule texts the way the database would, from a small world of sessions, team rows
 * (with their cStatus), assignments, ended (user, case) pairs and admins. It reads the rule from the text itself:
 * which of the four shapes the text is (one session, many sessions, one case, many cases) and whether its TeamRelation
 * clause carries the active test (`t."cStatus" = 'A'`). So a spec proves both that a route asks a rule and what that
 * rule then decides, and a route still running an any-status text lets the inactive member through here.
 * Task 20 fix round 3b (M1): the ended test is read from the text too; a text without public.et_case_access_ended
 * (CASES_LIST_AUDIENCE_LIMIT_OFF_SQL, asked while CASE_ACCESS_ENFORCE is off) lets an ended person through here.
 * Task 31 fix round 2 (I3): a row with `preference: true` is one an issue path wrote ("bAssigned" false: issue/setdefault,
 * issue/updateHighlightIssueIds); it opens nothing for a text that tests `d."bAssigned" IS TRUE`, and still does for a
 * text without the test, so a reader that forgot the marker fails here.
 * Any other text goes to `other` (default: { success: false }, as an unknown query fails).
 */

export interface SessionRuleWorld {
  /** lower-case session id -> its case; a deleted session is never visible. */
  readonly sessions: Readonly<Record<string, { readonly nCaseid: string; readonly deleted?: boolean }>>;
  /** TeamRelation rows. */
  readonly team: ReadonlyArray<{ readonly nUserid: string; readonly nCaseid: string; readonly cStatus: string }>;
  /** RSessionDetail rows; `deleted` = "dDelDt" set (taken off the session; counts only for a text without the test). */
  readonly assigned: ReadonlyArray<{ readonly nUserid: string; readonly nSesid: string; readonly deleted?: boolean; readonly preference?: boolean }>;
  /** (user, case) pairs whose access has ended; as public.et_case_access_ended, only for a user with a team row there. */
  readonly ended?: ReadonlyArray<{ readonly nUserid: string; readonly nCaseid: string }>;
}

export type SessionRuleShape = 'session' | 'sessions' | 'case' | 'cases';

const norm = (sql: string): string => sql.replace(/\s+/g, ' ').trim();
const ACTIVE_TEAM = `t."cStatus" = 'A'`;
const lc = (value: unknown): string => String(value ?? '').toLowerCase();

/** Which session rule a text is, or null for any other text. */
export function sessionRuleShape(text: string): SessionRuleShape | null {
  const t = norm(text);
  if (!t.includes('"RSessionDetail"') || !t.includes('"TeamRelation"')) return null;
  if (t.startsWith('SELECT 1 FROM "RSessionMaster" r WHERE r."nSesid" = $1 AND r."dDelDt" IS NULL AND (')) return 'session';
  if (t.startsWith('SELECT r."nSesid" FROM "RSessionMaster" r WHERE r."nSesid" = ANY($1::uuid[]) AND r."dDelDt" IS NULL AND (')) return 'sessions';
  if (t.startsWith('SELECT 1 WHERE EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND')) return 'case';
  if (t.startsWith('SELECT c.id AS "nCaseid" FROM unnest($1::uuid[]) AS c(id) WHERE EXISTS (SELECT 1 FROM "TeamRelation"')) return 'cases';
  return null;
}

/** Does the text's TeamRelation clause carry the active test? */
export function isActiveOnlyRule(text: string): boolean {
  return norm(text).includes(ACTIVE_TEAM);
}

/** Does the text's assignment clause skip deleted rows (`d."dDelDt" IS NULL`; Task 30 fix round 1, Minor M1)? */
export function skipsDeletedAssignments(text: string): boolean {
  return /\bd\."dDelDt" IS NULL/.test(norm(text));
}

/** Does the text's assignment clause require the assignment marker (`d."bAssigned" IS TRUE`; Task 31 fix round 2, I3)? */
export function requiresAssignmentMarker(text: string): boolean {
  return /\bd\."bAssigned" IS TRUE/.test(norm(text));
}

/** Does the text carry the access-limit test (public.et_case_access_ended)? */
export function hasEndedTest(text: string): boolean {
  return norm(text).includes('public.et_case_access_ended');
}

/** The answer a session rule text gives for `params` in `world` (rows as PostgreSQL would return them). */
export function answerSessionRule(world: SessionRuleWorld, text: string, params: readonly unknown[]): { success: true; data: any[] } | null {
  const shape = sessionRuleShape(text);
  if (!shape) return null;
  const activeOnly = isActiveOnlyRule(text);
  const endedTest = hasEndedTest(text);
  const user = lc(params[1]);
  const hasRow = (nCaseid: string, active: boolean) =>
    world.team.some((r) => lc(r.nUserid) === user && lc(r.nCaseid) === nCaseid && (!active || r.cStatus === 'A'));
  const ended = (nCaseid: string) =>
    endedTest && hasRow(nCaseid, false) && (world.ended ?? []).some((e) => lc(e.nUserid) === user && lc(e.nCaseid) === nCaseid);
  const liveOnly = skipsDeletedAssignments(text);
  const markerOnly = requiresAssignmentMarker(text);
  const assignedTo = (nSesid: string) =>
    world.assigned.some((a) => lc(a.nUserid) === user && lc(a.nSesid) === nSesid && !(liveOnly && a.deleted) && !(markerOnly && a.preference));
  const caseOfLive = (nSesid: string): string | null => {
    const row = world.sessions[nSesid];
    return row && !row.deleted ? lc(row.nCaseid) : null;
  };
  const seesSession = (nSesid: string) => {
    const nCaseid = caseOfLive(nSesid);
    return !!nCaseid && !ended(nCaseid) && (assignedTo(nSesid) || hasRow(nCaseid, activeOnly));
  };
  const listsCase = (nCaseid: string) =>
    !ended(nCaseid)
    && (hasRow(nCaseid, activeOnly) || Object.keys(world.sessions).some((s) => caseOfLive(s) === nCaseid && assignedTo(s)));
  const ids = (Array.isArray(params[0]) ? params[0] : []).map(lc);
  switch (shape) {
    case 'session': return { success: true, data: seesSession(lc(params[0])) ? [{ '?column?': 1 }] : [] };
    case 'sessions': return { success: true, data: ids.filter(seesSession).map((nSesid) => ({ nSesid })) };
    case 'case': return { success: true, data: listsCase(lc(params[0])) ? [{ '?column?': 1 }] : [] };
    case 'cases': return { success: true, data: ids.filter(listsCase).map((nCaseid) => ({ nCaseid })) };
  }
}

/** A `rowQuery` stand-in: the session rules from `world`, any other text from `other`. */
export function sessionRuleRowQuery(
  world: SessionRuleWorld,
  other: (text: string, params: any[]) => any = () => ({ success: false, error: 'unknown query' }),
) {
  return jest.fn(async (text: string, params: any[] = []) => answerSessionRule(world, text, params) ?? other(text, params));
}
