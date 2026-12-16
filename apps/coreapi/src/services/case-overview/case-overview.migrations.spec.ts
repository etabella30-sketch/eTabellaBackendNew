import * as fs from 'fs';
import * as path from 'path';

/*
 * The Case Overview migrations (2026-12-16a/b/c) and their rollbacks, read as text (final review FI5 and FI2).
 *
 * FI5: 16a had its database guard before BEGIN and no ON_ERROR_STOP, so psql run against the wrong database printed the
 * guard's error and went on to create the function anyway. Every script must stop on the first error and refuse inside
 * its own transaction, before anything is created or dropped: `\set ON_ERROR_STOP on`, then `BEGIN;`, then the guard,
 * then the statements, then `COMMIT;`. A psql run against a scratch database proves the same on a real server (see the
 * fix-wave report); this spec keeps the order from drifting back.
 *
 * FI2: the two coreapi entry points run with `SET jit = off` (the S1 Case Home lesson: JIT costs about a second per
 * call on production for a plan that runs in milliseconds); their _test.sql checks pg_proc.proconfig as well.
 */
const ROOT = path.resolve(__dirname, '../../../../..');
const dir = path.join(ROOT, 'migrations');
const base = (tag: string) => `dev_etabella_tech_uuid_2026-12-16${tag}`;
const SCRIPTS = [
  `${base('a')}_case_overview_summary.sql`,
  `${base('a')}_case_overview_summary_rollback.sql`,
  `${base('b')}_case_key_dates.sql`,
  `${base('b')}_case_key_dates_rollback.sql`,
  `${base('c')}_case_overview_changes.sql`,
  `${base('c')}_case_overview_changes_rollback.sql`,
];
const read = (file: string) => fs.readFileSync(path.join(dir, file), 'utf8').replace(/\r\n/g, '\n');

/** The script without comment lines and blank lines, one entry per remaining line, trimmed. */
function codeLines(sql: string): string[] {
  return sql.split('\n').map((l) => l.trim()).filter((l) => l !== '' && !l.startsWith('--'));
}

describe('Case Overview migrations: the guard stops psql before anything is created (final review FI5)', () => {
  for (const file of SCRIPTS) {
    describe(file, () => {
      const lines = codeLines(read(file));
      const at = (re: RegExp) => lines.findIndex((l) => re.test(l));

      it('starts with \\set ON_ERROR_STOP on, then BEGIN;, then the database guard', () => {
        expect(lines[0]).toBe('\\set ON_ERROR_STOP on');
        expect(lines[1]).toBe('BEGIN;');
        expect(lines[2]).toMatch(/^DO \$guard\$$/);
      });

      it('the guard refuses a database outside the list with RAISE EXCEPTION', () => {
        const guard = lines.slice(2, at(/^\$guard\$;$/) + 1).join('\n');
        expect(guard).toMatch(/current_database\(\) NOT IN \('etabella_tech_uuid', 'etabella_rg', 'etabella'\)/);
        expect(guard).toMatch(/RAISE EXCEPTION/);
      });

      it('creates, drops or alters nothing before the guard has run', () => {
        const guardEnd = at(/^\$guard\$;$/);
        expect(guardEnd).toBeGreaterThan(2);
        const firstChange = at(/^(CREATE|DROP|ALTER|INSERT|UPDATE|DELETE|TRUNCATE|GRANT|REVOKE|COMMENT)\b/i);
        expect(firstChange).toBeGreaterThan(guardEnd);
      });

      it('has one BEGIN; and ends with COMMIT;', () => {
        expect(lines.filter((l) => l === 'BEGIN;')).toHaveLength(1);
        expect(lines[lines.length - 1]).toBe('COMMIT;');
      });
    });
  }
});

describe('Case Overview entry points run with jit off (final review FI2)', () => {
  for (const [file, fn] of [
    [`${base('a')}_case_overview_summary.sql`, 'et_case_overview_summary'],
    [`${base('c')}_case_overview_changes.sql`, 'et_case_overview_changes'],
  ]) {
    it(`${fn}: SET jit = off in its header`, () => {
      const sql = read(file);
      const header = new RegExp(`CREATE OR REPLACE FUNCTION public\\.${fn}\\(parameter json, ref refcursor\\)\\s*RETURNS refcursor[^$]*?SET jit = off[^$]*?AS \\$`);
      expect(sql).toMatch(header);
    });
  }
});
