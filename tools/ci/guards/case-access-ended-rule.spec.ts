import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 27 R2: "a super admin is never ended" is enforced in ONE place, public.et_case_access_ended (made so by
 * assets/sql-migrations/2026-12-06d_access_limit_super_admin_never_ended.up.sql). That is only true while every ended
 * test in the apps calls the function instead of comparing "dAccessEnd" with the clock itself. This guard:
 *   1. fails when production TypeScript (apps/<app>/src, libs/<lib>/src, not specs or test helpers, not the pinned
 *      files) or a migration dated after 06d (the function's own body aside) holds "dAccessEnd" in one SQL expression
 *      with the clock, a $n parameter or a comparison operator (token-window rule, fix round 1 I3);
 *   2. pins the files whose SQL calls the function (the Task 27 report, A.2), so a new one is added knowingly;
 *   3. checks that the newest migration defining the function keeps the super-admin exclusion.
 */
const ROOT = path.resolve(__dirname, '..', '..', '..');
const MIGRATIONS = path.join(ROOT, 'assets', 'sql-migrations');

function sources(): string[] {
  const out: string[] = [];
  const walk = (dir: string): void => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      if (e.name === 'node_modules' || e.name === 'testing') continue;
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name.endsWith('.ts') && !/\.spec\.ts$|spec-[\w-]*\.ts$|[\w-]*-spec\.ts$/.test(e.name)) out.push(p);
    }
  };
  for (const top of ['apps', 'libs']) {
    for (const pkg of fs.readdirSync(path.join(ROOT, top), { withFileTypes: true })) {
      const src = path.join(ROOT, top, pkg.name, 'src');
      if (pkg.isDirectory() && fs.existsSync(src)) walk(src);
    }
  }
  return out;
}

const rel = (p: string): string => path.relative(ROOT, p).split(path.sep).join('/');

/** Files whose SQL reads the ended rule (Task 27 report A.2). */
const USERS_OF_THE_RULE = [
  'apps/coreapi/src/modules/notifications/notifications.query.ts',
  'apps/coreapi/src/services/bundle/recent-files-gate.ts', // Task 31 fix round 2, out of scope 2
  'apps/coreapi/src/services/case-overview/case-overview.service.ts', // Case overview Task 2 (2026-12-16): a Case Admin whose access ended gets 403
  'apps/coreapi/src/services/ocrqueue/ocrqueue.service.ts', // Task 31 fix round 2, fix1-M3
  'apps/coreapi/src/services/doclink/doclink-create-gate.ts',
  'apps/coreapi/src/services/user-dashboard/activity-feed.query.ts',
  'apps/presentation/src/services/code-table-access.ts', // Task 31 fix round 2, fix1-M6
  'apps/realtime-server/src/events/realtime-access-sweep.ts',
  'apps/realtime-server/src/events/realtime-socket-access.ts',
  'apps/realtime-server/src/services/session/realtime-entry.service.ts',
  'apps/realtime-server/src/services/session/session-access-gate.ts',
  'apps/socket-app/src/events/socket-room-access.ts',
  'libs/permissions/src/case-access-limit.ts',
  'libs/permissions/src/case-membership.ts',
  'libs/permissions/src/case-object-change.ts',
  'libs/permissions/src/mark-audience.ts',
].sort();

/*
 * Task 27 fix round 1 (I3): a token-window rule. Every SQL identifier "dAccessEnd" is looked at together with the
 * tokens around it, up to WINDOW on each side and never past a clause keyword, ';' or a backtick (one SQL
 * expression). The occurrence is an inline ended test when that window holds the clock (now(),
 * CURRENT_TIMESTAMP, clock_timestamp(), localtimestamp), a parameter ($n) or a comparison operator. IS [NOT] NULL is
 * not an ended test and is not flagged; neither is the assignment in "SET "dAccessEnd" = ...".
 */
const WINDOW = 8;
// A '...' token is a SQL literal only when it holds no double quote and no line break; otherwise the quote is a TS
// string delimiter around SQL (e.g. 'SELECT ... "dAccessEnd" ...') and the SQL inside it is tokenised.
const TOKEN = /"(?:[^"]|"")*"|'(?:[^'"\n]|'')*'|\$\d+|::|<=|>=|<>|!=|=|<|>|[A-Za-z_][A-Za-z0-9_]*|\d+(?:\.\d+)?|[^\s]/g;
const BOUNDARY = new Set(['SELECT', 'FROM', 'WHERE', 'AND', 'OR', 'ON', 'WHEN', 'THEN', 'ELSE', 'END', 'JOIN', 'GROUP',
  'ORDER', 'HAVING', 'RETURNING', 'SET', 'VALUES', 'LIMIT', 'UNION', 'USING', ';', '`']);
const CLOCK = new Set(['CURRENT_TIMESTAMP', 'CLOCK_TIMESTAMP', 'LOCALTIMESTAMP', 'NOW', 'STATEMENT_TIMESTAMP', 'TRANSACTION_TIMESTAMP']);
const COMPARISON = new Set(['<=', '>=', '<>', '!=', '=', '<', '>']);

function inlineEndedTests(text: string): string[] {
  const tokens = text.match(TOKEN) ?? [];
  const up = tokens.map((t) => t.toUpperCase());
  const hits: string[] = [];
  tokens.forEach((t, at) => {
    if (t !== '"dAccessEnd"') return;
    let lo = at;
    while (lo > 0 && at - lo < WINDOW && !BOUNDARY.has(up[lo - 1])) lo--;
    let hi = at;
    while (hi < tokens.length - 1 && hi - at < WINDOW && !BOUNDARY.has(up[hi + 1])) hi++;
    // SET "dAccessEnd" = ... / SET t."dAccessEnd" = ...: an assignment, not a comparison.
    const qualified = lo <= at - 2 && tokens[at - 1] === '.';
    const assigned = up[(qualified ? at - 2 : at) - 1] === 'SET' && tokens[at + 1] === '=';
    for (let k = lo; k <= hi; k++) {
      if (k === at || (assigned && k === at + 1)) continue;
      const clock = CLOCK.has(up[k]) && (up[k] !== 'NOW' && up[k] !== 'CLOCK_TIMESTAMP' && up[k] !== 'STATEMENT_TIMESTAMP'
        && up[k] !== 'TRANSACTION_TIMESTAMP' || tokens[k + 1] === '(');
      if (clock || /^\$\d+$/.test(tokens[k]) || COMPARISON.has(tokens[k])) {
        hits.push(tokens.slice(lo, hi + 1).join(' '));
        return;
      }
    }
  });
  return hits;
}

/** Comment lines (TS // and block-comment bodies, SQL --) are not code. */
const stripComments = (text: string): string => text.replace(/^\s*(\*|\/\/|--).*$/gm, '');

/** The body of public.et_case_access_ended in a migration: the one place the rule is written out. */
const withoutEndedFunction = (sql: string): string =>
  sql.replace(/CREATE OR REPLACE FUNCTION public\.et_case_access_ended\([\s\S]*?\$fn\$;/g, '');

/** Migrations after the one that made a super admin never ended: they must not inline the rule again. */
const R2_MIGRATION = '2026-12-06d_access_limit_super_admin_never_ended.up.sql';

describe('the inline ended-test detector (Task 27 fix 1, I3)', () => {
  it.each([
    ['max() then <= now()', 'WHERE max(t."dAccessEnd") <= now()'],
    ['COALESCE then <= now()', `AND COALESCE(t."dAccessEnd", 'infinity') <= now()`],
    ['CURRENT_TIMESTAMP >', 'WHERE CURRENT_TIMESTAMP > t."dAccessEnd"'],
    ['$1::timestamptz >=', 'WHERE $1::timestamptz >= t."dAccessEnd"'],
    ['::timestamptz <=', 'WHERE t."dAccessEnd"::timestamptz <= now()'],
    ['clock_timestamp()', 'WHERE t."dAccessEnd" < clock_timestamp()'],
    ['localtimestamp', 'AND localtimestamp >= t."dAccessEnd"'],
    ['a parameter without an operator', 'WHERE t."dAccessEnd" BETWEEN $2 AND $3'],
    ['the plain rule', 'WHERE t."dAccessEnd" <= now()'],
    ['SQL in a single-quoted TS string', `const Q = 'SELECT 1 FROM t WHERE t."dAccessEnd" <= now()';`],
    ['SQL split over concatenated TS strings', `const Q = 'SELECT 1 FROM t WHERE ' +
  't."dAccessEnd" < $1';`],
    ['over two lines', 'WHERE t."dAccessEnd"' + String.fromCharCode(10) + '        <= now()'],
  ])('flags %s', (_label, sql) => {
    expect(inlineEndedTests(sql)).not.toEqual([]);
  });

  it.each([
    ['a plain select of the column', 'SELECT t."dAccessEnd" FROM public."TeamRelation" t WHERE t."nCaseid" = $1::uuid'],
    ['IS NULL', 'SELECT CASE WHEN bool_or(t."dAccessEnd" IS NULL) THEN NULL ELSE max(t."dAccessEnd") END AS "dOld" FROM x t WHERE t."nUserid" = $2'],
    ['IS NOT NULL inside the ended function call', 'WHERE public.et_case_access_ended(t."nUserid", t."nCaseid") AND t."dAccessEnd" IS NOT NULL'],
    ['an assignment in an UPDATE', 'UPDATE public."TeamRelation" t SET "dAccessEnd" = v_end WHERE t."nCaseid" = v_case'],
    ['a JSON key and a TS property', `jsonb_build_object('dAccessEnd', m.d); if (row.dAccessEnd > now) {}`],
  ])('does not flag %s', (_label, sql) => {
    expect(inlineEndedTests(sql)).toEqual([]);
  });
});

describe('access limit: one ended rule, and a super admin is never ended (Task 27 R2)', () => {
  const files = sources().map((p) => ({ p: rel(p), text: fs.readFileSync(p, 'utf8') }));

  it('no production SQL (TS sources, migrations after 06d) compares "dAccessEnd" with the clock, a parameter or an operator', () => {
    const pinned = new Set(USERS_OF_THE_RULE);
    const inline = files
      .filter((f) => !pinned.has(f.p))
      .flatMap((f) => inlineEndedTests(stripComments(f.text)).map((w) => `${f.p}: ${w}`));
    const migrations = fs.readdirSync(MIGRATIONS)
      .filter((n) => n.endsWith('.up.sql') && n > R2_MIGRATION)
      .flatMap((n) => inlineEndedTests(withoutEndedFunction(stripComments(fs.readFileSync(path.join(MIGRATIONS, n), 'utf8'))))
        .map((w) => `assets/sql-migrations/${n}: ${w}`));
    expect([...inline, ...migrations]).toEqual([]);
  });

  it('the scan reaches a migration that inlines the rule (and skips the ended function body)', () => {
    const body = 'CREATE OR REPLACE FUNCTION public.et_case_access_ended(p uuid, c uuid) RETURNS boolean LANGUAGE sql AS $fn$ SELECT t."dAccessEnd" <= now() $fn$;';
    expect(inlineEndedTests(withoutEndedFunction(body))).toEqual([]);
    expect(inlineEndedTests(withoutEndedFunction(body + ' CREATE FUNCTION x() AS $q$ SELECT 1 WHERE t."dAccessEnd" <= now() $q$;'))).toHaveLength(1);
    expect('2026-12-07_x.up.sql' > R2_MIGRATION).toBe(true);
    expect('2026-12-06c_access_limit_case_admin_target.up.sql' > R2_MIGRATION).toBe(false);
  });

  it('every file that reads the ended rule calls public.et_case_access_ended (pinned list)', () => {
    const users = files.filter((f) => /et_case_access_ended\s*\(/.test(f.text.replace(/^\s*(\*|\/\/).*$/gm, ''))).map((f) => f.p).sort();
    expect(users).toEqual(USERS_OF_THE_RULE);
  });

  it('the newest migration that defines et_case_access_ended excludes a current super admin', () => {
    const defining = fs.readdirSync(MIGRATIONS)
      .filter((n) => n.endsWith('.up.sql'))
      .sort()
      .filter((n) => /CREATE OR REPLACE FUNCTION public\.et_case_access_ended\(/.test(fs.readFileSync(path.join(MIGRATIONS, n), 'utf8')));
    // Task 30 R1: 2026-12-06g (active rows decide) is now the newest definition; it keeps the super-admin exclusion.
    expect(defining.at(-1)).toBe('2026-12-06g_inactive_row_no_case_access.up.sql');
    const text = fs.readFileSync(path.join(MIGRATIONS, defining.at(-1)!), 'utf8').replace(/\s+/g, ' ');
    const body = text.slice(text.indexOf('CREATE OR REPLACE FUNCTION public.et_case_access_ended('));
    expect(body.slice(0, body.indexOf('$fn$;'))).toContain(
      'AND NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_userid AND u."isAdmin" IS TRUE)');
  });
});
