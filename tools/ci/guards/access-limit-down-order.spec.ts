import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 27 fix round 1 (M7): 2026-12-06c's rollback must refuse while 2026-12-06d is applied (06d's set body builds on
 * 06c's). Static check of the order guard: it runs inside the script's transaction, before any CREATE OR REPLACE, and
 * refuses exactly when the live et_case_accesslimit_set body hash is the one 06d installs.
 */
const MIGRATIONS = path.resolve(__dirname, '..', '..', '..', 'assets', 'sql-migrations');
const read = (n: string): string => fs.readFileSync(path.join(MIGRATIONS, n), 'utf8');

/** The hash 06d accepts as "its own" set body (the second value of its set drift check). */
function ownSetHash(up06d: string): string {
  const m = /h_set NOT IN \('([0-9a-f]{32})', '([0-9a-f]{32})'\)/.exec(up06d);
  if (!m) throw new Error('06d set drift check not found');
  return m[2];
}

/** Problems with a rollback script's order guard against the given 06d set hash; [] when it is right. */
function orderGuardProblems(down: string, hash06d: string): string[] {
  const problems: string[] = [];
  const begin = down.search(/^BEGIN;/m);
  const firstCreate = down.search(/^CREATE OR REPLACE FUNCTION/m); // statements, not the header comment
  const guard = down.search(/DO \$\$\s*DECLARE\s*h_set text := \(SELECT md5\(btrim\(regexp_replace\(p\.prosrc, '\\s\+', ' ', 'g'\)\)\)/);
  if (guard < 0) return ['no order guard reading the live et_case_accesslimit_set hash'];
  if (begin < 0 || guard < begin) problems.push('the guard is not inside the transaction');
  if (firstCreate >= 0 && guard > firstCreate) problems.push('the guard runs after a CREATE OR REPLACE');
  const block = down.slice(guard, down.indexOf('END $$;', guard));
  if (!block.includes(`to_regprocedure('public.et_case_accesslimit_set(json, refcursor)')`)) problems.push('the guard reads another function');
  if (!new RegExp(`IF h_set = '${hash06d}' THEN\\s*RAISE EXCEPTION`).test(block)) problems.push('the guard does not refuse the 06d body');
  return problems;
}

describe('2026-12-06c rollback refuses while 2026-12-06d is applied (Task 27 fix 1, M7)', () => {
  const up06d = read('2026-12-06d_access_limit_super_admin_never_ended.up.sql');
  const down06c = read('2026-12-06c_access_limit_case_admin_target.down.sql');

  it('06d installs the set body hash the guard refuses', () => {
    expect(ownSetHash(up06d)).toBe('365168ab212a760ef679c43f99574dc1');
  });

  it('06c.down holds the order guard, in its transaction, before any function is replaced', () => {
    expect(orderGuardProblems(down06c, ownSetHash(up06d))).toEqual([]);
  });

  it('the check rejects a rollback without the guard, and one whose guard comes too late', () => {
    expect(orderGuardProblems('BEGIN;\nCREATE OR REPLACE FUNCTION x() ...;\nCOMMIT;', 'ab'.repeat(16))).not.toEqual([]);
    const late = down06c.replace(/-- Order guard[\s\S]*?END \$\$;\n/, '') + '\n' + /-- Order guard[\s\S]*?END \$\$;\n/.exec(down06c)![0];
    expect(orderGuardProblems(late, ownSetHash(up06d))).toContain('the guard runs after a CREATE OR REPLACE');
  });
});
