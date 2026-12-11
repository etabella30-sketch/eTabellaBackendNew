import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 30 fix round 1 (Minor M1, controller ruling 2026-12-06: "deleted assignments do not count"). A session assignment
 * (RSessionDetail row) that the session editor removed keeps its row with "dDelDt" set (et_realtime_insertupdate_session).
 * Since C1 the assignment is the only way into a case for a person with no ACTIVE team row (the live session and the
 * own-work exception), so every assignment test in the route SQL must skip deleted rows, as the RT entry check
 * (realtime-entry.service.ts) already does. Each `"RSessionDetail" <alias>` in the listed files must be followed, inside
 * the same EXISTS / FROM clause, by `<alias>."dDelDt" IS NULL`.
 */
const ROOT = path.resolve(__dirname, '..', '..', '..');

const FILES: readonly string[] = [
  'libs/permissions/src/case-membership.ts',
  'apps/realtime-server/src/events/realtime-socket-access.ts',
  'apps/realtime-server/src/services/session/session-access-gate.ts',
  'apps/realtime-server/src/services/session/realtime-entry.service.ts',
  'apps/coreapi/src/services/doclink/doclink-create-gate.ts',
  'apps/authapi/src/services/auth/edge-token.directory.ts',
];

/** `<file>:<line> <alias>` for each RSessionDetail use in SQL text whose clause has no `<alias>."dDelDt" IS NULL`. */
export function deletedRowsCounted(rel: string, text: string): string[] {
  const out: string[] = [];
  const re = /"RSessionDetail"\s+(?:AS\s+)?([a-z_]\w*)/g;
  for (const m of text.matchAll(re)) {
    const lineStart = text.lastIndexOf('\n', m.index!) + 1;
    if (/^\s*(\*|\/\/)/.test(text.slice(lineStart, m.index!))) continue; // a comment, not SQL
    const alias = m[1];
    // The clause: up to the end of the SQL statement text (closing backtick) or 700 characters, whichever is first.
    const tick = text.indexOf('`', m.index!);
    const end = Math.min(tick < 0 ? text.length : tick, m.index! + 700);
    const clause = text.slice(m.index!, end);
    if (!new RegExp(`\\b${alias}\\."dDelDt"\\s+IS\\s+NULL`).test(clause)) {
      out.push(`${rel}:${text.slice(0, m.index!).split('\n').length} ${alias}`);
    }
  }
  return out;
}

describe('session assignments removed by the session editor do not count (Task 30 fix round 1, Minor M1)', () => {
  it.each(FILES)('%s: every assignment test skips deleted RSessionDetail rows', (rel) => {
    const text = fs.readFileSync(path.join(ROOT, rel), 'utf8');
    expect(text).toContain('"RSessionDetail"');
    expect(deletedRowsCounted(rel, text)).toEqual([]);
  });

  it('the check finds an assignment test without the deleted-row test, and passes one with it', () => {
    const bad = 'const S = `SELECT 1 WHERE EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nUserid" = $1)`;';
    const good = 'const S = `SELECT 1 WHERE EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nUserid" = $1 AND d."dDelDt" IS NULL)`;';
    const otherAlias = 'const S = `SELECT 1 FROM "RSessionDetail" sd JOIN "RSessionMaster" r ON r."dDelDt" IS NULL WHERE sd."nUserid" = $1`;';
    expect(deletedRowsCounted('f.ts', bad)).toEqual(['f.ts:1 d']);
    expect(deletedRowsCounted('f.ts', good)).toEqual([]);
    expect(deletedRowsCounted('f.ts', otherAlias)).toEqual(['f.ts:1 sd']);
    expect(deletedRowsCounted('f.ts', ' * reads "RSessionDetail" d rows\n')).toEqual([]);
  });
});
