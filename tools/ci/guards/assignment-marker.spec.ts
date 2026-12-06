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
