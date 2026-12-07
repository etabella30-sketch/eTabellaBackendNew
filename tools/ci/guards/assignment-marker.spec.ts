import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 31 fix round 2 (I3; owner decision 2026-12-06 "Add a marker"): an RSessionDetail row grants access only when a
 * real assignment wrote it ("bAssigned" IS TRUE, migration 2026-12-07a); rows the preference paths write
 * (issue/setdefault, issue/updateHighlightIssueIds, the venue box upload) stay false. Every SQL text in the apps and libs
 * that reads "RSessionDetail" <alias> must test <alias>."bAssigned" IS TRUE next to its "dDelDt" IS NULL, so a new
 * reader cannot forget it. The legacy desktop app (apps/realtime, SQLite) is not a cloud reader and is skipped.
 */
const REPO = path.resolve(__dirname, '..', '..', '..');
const ROOTS = ['apps', 'libs'];
const SKIP = [/^apps[\\/]realtime[\\/]/];

function files(dir: string): string[] {
  const out: string[] = [];
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) { if (e.name !== 'node_modules' && e.name !== 'dist') out.push(...files(p)); }
    else if (e.name.endsWith('.ts') && !e.name.endsWith('.spec.ts')) out.push(p);
  }
  return out;
}

/** Comment lines blanked (keeps offsets), so a doc comment naming the table is not a reader. */
function code(text: string): string {
  return text.split(/\r?\n/).map((l) => (/^\s*(\*|\/\/|\/\*)/.test(l) ? ' '.repeat(l.length) : l)).join('\n');
}

export function readersWithoutMarker(rel: string, text: string): string[] {
  const src = code(text);
  const bad: string[] = [];
  const re = /"RSessionDetail"\s+(?:AS\s+)?([A-Za-z_]\w*)/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(src))) {
    const alias = m[1];
    if (/^(ON|WHERE|JOIN|SET)$/i.test(alias)) continue;
    const window = src.slice(m.index, m.index + 600);
    const del = window.indexOf(`${alias}."dDelDt" IS NULL`);
    const marker = window.indexOf(`${alias}."bAssigned" IS TRUE`);
    if (marker < 0 || (del >= 0 && marker < del)) {
      const line = src.slice(0, m.index).split('\n').length;
      bad.push(`${rel}:${line} ("RSessionDetail" ${alias})`);
    }
  }
  return bad;
}

/*
 * Task 31 fix round 3 (review M1): the same rule for the SQL functions. For each function name, the NEWEST body in
 * assets/sql-migrations (file name order; .down / .test / rollback / smoke files skipped) that reads "RSessionDetail"
 * must test "bAssigned" IS TRUE for that read, unless the function is allow-listed below with its reason.
 * Task 31 fix round 4 (M4): and "dDelDt" IS NULL, both in the read's own ON / WHERE (readScope), not merely nearby.
 * Limit: only functions that have a body in assets/sql-migrations are seen. A function that exists only in the database
 * (its source only in sp-audit/sp, never in a migration) is outside this check.
 */
const MIGRATIONS = path.join(REPO, 'assets', 'sql-migrations');
const SQL_SKIP = /(\.down\.sql|\.test\.sql|_rollback\.sql|_smoke_test\.sql|_backfill\.sql)$/;

/** Functions that touch "RSessionDetail" but grant no access by it (reason kept with the name). */
export const SQL_ALLOW: Record<string, string> = {
  'public.et_realtime_assignment': 'the assignment writer itself: its reads de-duplicate the insert and pick the rows of people taken off (2026-12-07c keeps listed people and preference-only rows)',
  'public.et_realtime_sync_sessions': 'writer: the venue sync inserts the team rows, marked true',
  'public.et_realtime_defaultvalueupdate': 'issue-path writer: issue/setdefault preference row (stays false by design)',
  'public.et_realtime_update_default_h_issue': 'issue-path writer: updateHighlightIssueIds preference row (stays false by design)',
  'public.et_realtime_sync_sessiondetail': 'issue-path writer: the venue box preference upload (stays false by design)',
  'public.et_rtedge_session_split': 'copies Part 1 rows to Part 2 WITH their own "bAssigned" (2026-12-07b); it grants nothing itself',
  'public.et_dashboard_info': 'ref2 LEFT JOINs "RSessionDetail" without using it (every live session; coreapi dash-sessions-access cuts it per caller)',
  'realtime.et_realtime_sessiondata':'reads the caller\'s own preference row (default issues) after the app gate; no access decision',
  'public.et_realtime_sessiondata': 'reads the caller\'s own preference row (default issues) after the app gate; no access decision',
  'realtime.et_sessiondata': 'reads the caller\'s own preference row (default issues) after the app gate; no access decision',
};

function sqlCode(text: string): string {
  return text.replace(/\/\*[\s\S]*?\*\//g, (c) => c.replace(/[^\n]/g, ' ')).replace(/--[^\n]*/g, (c) => ' '.repeat(c.length));
}

/** Every CREATE FUNCTION in `text`: schema-qualified lower-case name and its body (between the dollar tags). */
export function sqlFunctions(text: string): Array<{ name: string; body: string }> {
  const out: Array<{ name: string; body: string }> = [];
  const re = /CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+([\w."]+)\s*\(/gi;
  let m: RegExpExecArray | null;
  while ((m = re.exec(text))) {
    const raw = m[1].replace(/"/g, '').toLowerCase();
    const name = raw.includes('.') ? raw : `public.${raw}`;
    const as = /\bAS\s+(\$\w*\$)/i.exec(text.slice(m.index));
    if (!as) continue;
    const start = m.index + as.index + as[0].length;
    const end = text.indexOf(as[1], start);
    if (end < 0) continue;
    out.push({ name, body: text.slice(start, end) });
  }
  return out;
}

/**
 * Task 31 fix round 4 (M4): the text that can filter a read, from its FROM / JOIN to the end of its own query level: its
 * ON clause and the WHERE of the same SELECT (with any parenthesised conditions inside it). The level ends at a `;`, at
 * the `)` that closes the subquery the read sits in, or at a clause that no longer filters its rows (a set operator,
 * GROUP BY, HAVING, ORDER BY, LIMIT, RETURNING, WINDOW). Text in string literals is not parsed (none of the bodies needs it).
 */
const SCOPE_END = /^(?:UNION|EXCEPT|INTERSECT|GROUP\s+BY|HAVING|ORDER\s+BY|LIMIT|RETURNING|WINDOW)\b/i;
export function readScope(src: string, start: number): string {
  let depth = 0;
  for (let i = start; i < src.length; i++) {
    const c = src[i];
    if (c === '(') depth++;
    else if (c === ')') {
      if (depth === 0) return src.slice(start, i);
      depth--;
    } else if (depth === 0) {
      if (c === ';') return src.slice(start, i);
      if (/[A-Za-z]/.test(c) && (i === 0 || !/\w/.test(src[i - 1])) && SCOPE_END.test(src.slice(i, i + 16))) return src.slice(start, i);
    }
  }
  return src.slice(start);
}

/** The reads of "RSessionDetail" in one function body whose own ON / WHERE does not test the marker AND "dDelDt" IS NULL. */
export function sqlReadersWithoutMarker(body: string): string[] {
  const src = sqlCode(body);
  const bad: string[] = [];
  const re = /\b(FROM|JOIN)\s+(?:public\.)?"RSessionDetail"(?:\s+(?:AS\s+)?([A-Za-z_]\w*))?/gi;
  let m: RegExpExecArray | null;
  while ((m = re.exec(src))) {
    let alias = m[2] ?? '';
    if (/^(ON|WHERE|JOIN|SET|LEFT|INNER|GROUP|ORDER|LIMIT)$/i.test(alias)) alias = '';
    const scope = readScope(src, m.index);
    const qual = alias ? `${alias}\\.` : '(?:\\w+\\.)?';
    const marked = new RegExp(`${qual}"bAssigned"\\s+IS\\s+TRUE`, 'i').test(scope);
    const live = new RegExp(`${qual}"dDelDt"\\s+IS\\s+NULL`, 'i').test(scope);
    if (!marked || !live) bad.push(`"RSessionDetail"${alias ? ' ' + alias : ''}`);
  }
  return bad;
}

/** The newest body per function name across the migration files (file name order). */
function newestBodies(): Map<string, { file: string; body: string }> {
  const newest = new Map<string, { file: string; body: string }>();
  for (const f of fs.readdirSync(MIGRATIONS).filter((n) => n.endsWith('.sql') && !SQL_SKIP.test(n)).sort()) {
    for (const fn of sqlFunctions(fs.readFileSync(path.join(MIGRATIONS, f), 'utf8'))) newest.set(fn.name, { file: f, body: fn.body });
  }
  return newest;
}

describe('SQL functions that read RSessionDetail test the assignment marker (Task 31 fix round 3, M1)', () => {
  it('the newest migration body of every function that reads "RSessionDetail" requires "bAssigned" IS TRUE (or is allow-listed)', () => {
    const bad: string[] = [];
    for (const [name, { file, body }] of newestBodies()) {
      if (SQL_ALLOW[name]) continue;
      for (const r of sqlReadersWithoutMarker(body)) bad.push(`${name} (${file}): ${r}`);
    }
    expect(bad).toEqual([]);
  });

  it('the functions 2026-12-07b fixed are covered and read the marker in their newest body', () => {
    const newest = newestBodies();
    for (const n of ['public.rt_entry_eligible', 'public.et_rtedge_assignments', 'public.et_realtime_assignedusers',
      'public.et_realtime_notification_users', 'public.et_realtime_livesession_bycaseid', 'public.get_livesession']) {
      expect(newest.get(n)?.file).toBe('2026-12-07b_assignment_marker_sql.up.sql');
    }
    expect(newest.get('public.et_rtedge_session_split')?.body).toMatch(/d\."bAssigned"/);
  });

  it('the check itself: the bodies before 2026-12-07b (its down file) are reported', () => {
    const down = fs.readFileSync(path.join(MIGRATIONS, '2026-12-07b_assignment_marker_sql.down.sql'), 'utf8');
    const flagged = sqlFunctions(down).filter((f) => !SQL_ALLOW[f.name] && sqlReadersWithoutMarker(f.body).length).map((f) => f.name).sort();
    expect(flagged).toEqual(['public.et_realtime_assignedusers', 'public.et_realtime_livesession_bycaseid', 'public.et_realtime_notification_users',
      'public.et_rtedge_assignments', 'public.get_livesession', 'public.rt_entry_eligible']);
  });

  it('the check itself: comments are ignored, an unaliased read needs the bare column, allow-listed names carry a reason', () => {
    expect(sqlReadersWithoutMarker('/* select * from "RSessionDetail" d */ select 1')).toEqual([]);
    expect(sqlReadersWithoutMarker('-- from "RSessionDetail" d\nselect 1')).toEqual([]);
    expect(sqlReadersWithoutMarker('select 1 from "RSessionDetail" where "nSesid" = x')).toEqual(['"RSessionDetail"']);
    expect(sqlReadersWithoutMarker('select 1 from "RSessionDetail" where "nSesid" = x and "bAssigned" is true and "dDelDt" is null')).toEqual([]);
    expect(sqlReadersWithoutMarker('select 1 from public."RSessionDetail" d where d."dDelDt" IS NULL AND d."bAssigned" IS TRUE')).toEqual([]);
    expect(sqlReadersWithoutMarker('select 1 from public."RSessionDetail" d where d."dDelDt" IS NULL AND e."bAssigned" IS TRUE')).toEqual(['"RSessionDetail" d']);
    for (const reason of Object.values(SQL_ALLOW)) expect(reason.trim().length).toBeGreaterThan(20);
  });

  it('Task 31 fix round 4 (M4): the marker AND "dDelDt" IS NULL, in the read\'s own ON / WHERE (same query level), not just nearby', () => {
    // dDelDt is required as well as the marker.
    expect(sqlReadersWithoutMarker('select 1 from "RSessionDetail" d where d."bAssigned" is true')).toEqual(['"RSessionDetail" d']);
    // In the ON clause of the join, or the WHERE of the same SELECT after another join: served.
    expect(sqlReadersWithoutMarker('select 1 from r join "RSessionDetail" d on d."nSesid" = r."nSesid" and d."dDelDt" is null and d."bAssigned" is true where r.x = 1')).toEqual([]);
    expect(sqlReadersWithoutMarker('select 1 from "RSessionDetail" d join x on x.a = d.a where (d."dDelDt" is null and d."bAssigned" is true)')).toEqual([]);
    // A marker in the NEXT statement, another subquery, or after GROUP BY does not cover this read.
    expect(sqlReadersWithoutMarker('select 1 from "RSessionDetail" d where d."nSesid" = x; select 1 from y where d."dDelDt" is null and d."bAssigned" is true'))
      .toEqual(['"RSessionDetail" d']);
    expect(sqlReadersWithoutMarker('select (select 1 from "RSessionDetail" d where d."nSesid" = x), (select 1 from y where d."dDelDt" is null and d."bAssigned" is true)'))
      .toEqual(['"RSessionDetail" d']);
    expect(sqlReadersWithoutMarker('select 1 from "RSessionDetail" d where d.x = 1 group by d.x having bool_and(d."dDelDt" is null and d."bAssigned" is true)'))
      .toEqual(['"RSessionDetail" d']);
    expect(sqlReadersWithoutMarker('select 1 from "RSessionDetail" d where d.x = 1 union select 1 from z d where d."dDelDt" is null and d."bAssigned" is true'))
      .toEqual(['"RSessionDetail" d']);
  });
});

describe('RSessionDetail readers test the assignment marker (Task 31 fix round 2, I3)', () => {
  it('every SQL text that reads "RSessionDetail" requires "bAssigned" IS TRUE', () => {
    const bad: string[] = [];
    for (const root of ROOTS) {
      for (const f of files(path.join(REPO, root))) {
        const rel = path.relative(REPO, f).replace(/\\/g, '/');
        if (SKIP.some((s) => s.test(rel))) continue;
        const text = fs.readFileSync(f, 'utf8');
        if (!text.includes('"RSessionDetail"')) continue;
        bad.push(...readersWithoutMarker(rel, text));
      }
    }
    expect(bad).toEqual([]);
  });

  it('the check itself: a reader without the marker is reported, one with it is not, a comment is ignored', () => {
    expect(readersWithoutMarker('x.ts', 'const S = `SELECT 1 FROM "RSessionDetail" d WHERE d."dDelDt" IS NULL`;')).toEqual(['x.ts:1 ("RSessionDetail" d)']);
    expect(readersWithoutMarker('x.ts', 'const S = `SELECT 1 FROM "RSessionDetail" d WHERE d."dDelDt" IS NULL AND d."bAssigned" IS TRUE`;')).toEqual([]);
    expect(readersWithoutMarker('x.ts', ' * reads "RSessionDetail" d rows\nconst a = 1;')).toEqual([]);
  });

  it('the migration that adds the marker and its backfill are in the repository', () => {
    const dir = path.join(REPO, 'assets', 'sql-migrations');
    for (const n of ['up', 'down', 'test']) expect(fs.existsSync(path.join(dir, `2026-12-07a_rsessiondetail_assigned_marker.${n}.sql`))).toBe(true);
    expect(fs.existsSync(path.join(dir, '2026-12-07a_rsessiondetail_assigned_marker_backfill.sql'))).toBe(true);
  });
});
