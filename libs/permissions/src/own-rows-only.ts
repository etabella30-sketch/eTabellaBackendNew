/**
 * Task 31 fix round 2 (re-review out of scope 4; Q1 "team only" applies inside the assigned session too). The 'session'
 * scope list routes (Mark Navigator lists) answer what their SPs read: the caller's rows OR rows shared with them. A
 * caller who reached the case only through a session assignment (no active team row; the interceptor marks the request,
 * CASE_ACCESS_ASSIGNED_ONLY in @app/global) gets their own rows only.
 *
 * Box-safe (no @app/global import): the request key is repeated here and pinned equal to the interceptor's by
 * libs/global/src/case-access/case-access-assigned-key.spec.ts.
 */
export const CASE_ACCESS_ASSIGNED_ONLY_KEY = 'etCaseAccessAssignedOnly';

/** Whether the case access interceptor passed this request's case only through an assignment. */
export function requestIsAssignedOnly(req: unknown): boolean {
  return !!req && typeof req === 'object' && (req as Record<string, unknown>)[CASE_ACCESS_ASSIGNED_ONLY_KEY] === true;
}

const lc = (v: unknown): string => String(v ?? '').toLowerCase();
const rowsOf = (c: unknown): Record<string, unknown>[] | null => (Array.isArray(c) ? (c as Record<string, unknown>[]) : null);

function idList(value: unknown): string[] | null {
  let list = value;
  if (typeof list === 'string') {
    try { list = JSON.parse(list); } catch { return null; }
  }
  return Array.isArray(list) ? list.map((v) => String(v)) : null;
}

/** The Mark Navigator cursors narrowed to the caller's own rows. Anything that is not a cursor list passes through. */
export function ownMarkCursors(cursors: unknown, callerId: string): unknown {
  if (!Array.isArray(cursors) || cursors.length === 0) return cursors;
  const first = rowsOf(cursors[0]);
  // The hosts' failure answer is [{ msg: -1, ... }]: not cursors.
  if (!first || (cursors.length === 1 && (cursors[0] as any)?.msg === -1)) return cursors;
  const me = lc(callerId);
  const marks = first.filter((row) => !!me && row && typeof row === 'object' && lc(row['nUserid']) === me);
  const kept = new Set(marks.map((row) => lc(row['nFSid'])).filter((id) => id && id !== 'undefined'));
  const out: unknown[] = [marks];
  const issues = rowsOf(cursors[1]);
  if (cursors.length > 1) {
    out.push(issues === null ? cursors[1] : issues.flatMap((row) => {
      if (row && row['jFSids'] !== undefined) {
        const ids = idList(row['jFSids']);
        const mine = (ids ?? []).filter((id) => kept.has(lc(id)));
        if (!mine.length) return [];
        return [{ ...row, jFSids: typeof row['jFSids'] === 'string' ? JSON.stringify(mine) : mine }];
      }
      return row && row['nFSid'] !== undefined && !kept.has(lc(row['nFSid'])) ? [] : [row];
    }));
  }
  const links = rowsOf(cursors[2]);
  if (cursors.length > 2) {
    out.push(links === null ? cursors[2] : links.filter((row) => !(row && row['nFSid'] !== undefined && !kept.has(lc(row['nFSid'])))));
  }
  return [...out, ...cursors.slice(3)];
}
