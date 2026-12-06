import * as crypto from 'crypto';
import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 30 fix round 2 (minor, re-review N8): pins the four 2026-12-06h bodies, so an accidental re-run of
 * 2026-12-05_case_access_limit.up.sql (which guards only rt_entry_eligible and silently puts back the 12-05
 * et_user_endedcases body, without the active-row test) is caught and has a known way back.
 *
 *  - Each 06h body hashes (the drift guard's own rule: md5 of the whitespace-collapsed prosrc) to the "after" value
 *    its drift guard accepts and the 06h test checks; an edit to a body without the guard and test moving with it fails.
 *  - Every 06h body carries the active-row test.
 *  - 06h is the LAST migration file that defines each of the four functions; a later file re-defining one fails here.
 *  - The 12-05 et_user_endedcases body hashes to the "before" value 06h accepts and lacks the active-row test: a
 *    re-run of 12-05 is detectable by the live hash (1e02a4f3... becomes 4807dc23...), and re-running 06h up puts the
 *    06h body back (its guard accepts the 12-05 body).
 */
const MIGRATIONS = path.resolve(__dirname, '..', '..', '..', 'assets', 'sql-migrations');
const read = (n: string): string => fs.readFileSync(path.join(MIGRATIONS, n), 'utf8');
const UP_06H = '2026-12-06h_inactive_row_case_lists.up.sql';
const TEST_06H = '2026-12-06h_inactive_row_case_lists.test.sql';
const UP_05 = '2026-12-05_case_access_limit.up.sql';

/** The 06h bodies by md5 (the drift guard's second value) and the body each one replaces (its first value). */
const PINNED: Record<string, { after: string; before: string }> = {
  et_ticket_caselist: { before: 'a548c4fc8f93391d791429d2990eff26', after: '331e9ca3a24b901d54b7db6e3793efd1' },
  et_activity_casels: { before: 'b315f9b434c820808b7300a408a54f27', after: '7496d6912e588d5dc3ace9049e979f1d' },
  et_dashboard_info: { before: 'c0b16f780c4dea96f5af725341d32885', after: 'a9ac745eb6c635bd80d875a16ba57ebf' },
  et_user_endedcases: { before: '4807dc23bc0252a79fed48ddc3559de4', after: '1e02a4f33419a358558043c486ce8795' },
};

/** prosrc of `public.<fn>` as the script creates it: the text between its dollar-quote tags. */
function bodyOf(sql: string, fn: string): string | undefined {
  const start = sql.search(new RegExp(`^CREATE OR REPLACE FUNCTION public\\.${fn}\\(`, 'm'));
  if (start < 0) return undefined;
  const open = /AS\s+(\$[A-Za-z_]*\$)/.exec(sql.slice(start));
  if (!open) throw new Error(`no body quote for ${fn}`);
  const from = start + open.index + open[0].length;
  const to = sql.indexOf(open[1], from);
  return sql.slice(from, to);
}

/** The drift guard's rule: md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))). */
const hashOf = (body: string): string => crypto.createHash('md5').update(body.replace(/\s+/g, ' ').trim()).digest('hex');

describe('2026-12-06h case-list bodies are pinned (Task 30 fix round 2, minor / N8)', () => {
  const up06h = read(UP_06H);

  it.each(Object.keys(PINNED))('%s: the 06h body hashes to the value the drift guard and the 06h test accept', (fn) => {
    const body = bodyOf(up06h, fn);
    expect(body).toBeDefined();
    expect(hashOf(body!)).toBe(PINNED[fn].after);
    expect(up06h).toContain(`h_${fn} NOT IN ('${PINNED[fn].before}', '${PINNED[fn].after}')`);
    expect(read(TEST_06H)).toContain(`pg_temp.h('${fn}') = '${PINNED[fn].after}'`);
  });

  it.each(Object.keys(PINNED))('%s: the 06h body has the active-row test', (fn) => {
    expect(bodyOf(up06h, fn)).toMatch(/"cStatus" = 'A'/);
  });

  it.each(Object.keys(PINNED))('%s: no migration after 06h re-defines it', (fn) => {
    const definers = fs.readdirSync(MIGRATIONS).filter((n) => n.endsWith('.up.sql')).sort()
      .filter((n) => bodyOf(read(n), fn) !== undefined);
    expect(definers[definers.length - 1]).toBe(UP_06H);
  });

  it('a re-run of 12-05 is detectable and recoverable: its et_user_endedcases body is the 06h "before" body, without the active test', () => {
    const body05 = bodyOf(read(UP_05), 'et_user_endedcases');
    expect(body05).toBeDefined();
    expect(hashOf(body05!)).toBe(PINNED.et_user_endedcases.before);
    expect(body05).not.toMatch(/"cStatus" = 'A'/);
  });
});
