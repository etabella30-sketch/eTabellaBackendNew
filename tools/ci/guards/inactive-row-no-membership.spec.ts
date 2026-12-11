import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 30 R1 (owner 2026-12-06, "Should 'Inactive' block ALL case access (pages and data), like removal does?" -
 * "Yes, block all."): a TeamRelation row whose "cStatus" is not 'A' counts as NO membership everywhere case access is
 * decided. This guard reads every production TypeScript file (apps/<app>/src, libs/<lib>/src; not specs or test
 * helpers) and finds each SQL reference to "TeamRelation" in code (comment lines dropped). Each one must carry the
 * active test ("cStatus" = 'A') in its own clause (the text up to the next EXISTS, the next "TeamRelation" or 400
 * characters), unless it is one of the reviewed exceptions below, which do not decide whether the caller may reach a
 * case. A new any-status membership text fails here and has to be made active-only or added knowingly.
 */
const ROOT = path.resolve(__dirname, '..', '..', '..');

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
const ACTIVE = /"cStatus"\s*=\s*\\?'A\\?'/;

/** "TeamRelation" references in one file's code whose clause has no active test. */
export function anyStatusClauses(text: string): number {
  const code = text.replace(/^\s*(\*|\/\/|--).*$/gm, '');
  let n = 0;
  const re = /"TeamRelation"/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(code))) {
    const rest = code.slice(m.index + '"TeamRelation"'.length);
    const stops = [rest.search(/\bEXISTS\b/), rest.search(/"TeamRelation"/), 400].filter((x) => x >= 0);
    if (!ACTIVE.test(rest.slice(0, Math.min(...stops)))) n++;
  }
  return n;
}

/**
 * Reviewed any-status references (file -> how many), each with why it does not decide the caller's own case access:
 */
const REVIEWED: Record<string, number> = {
  // The Case Admin TARGET protection (Task 27 I2): a Case Admin row of any status is protected from a non-super-admin
  // (demote, deactivate, limit, remove). Kept any-status on purpose: an inactive Case Admin reactivated regains the role.
  'apps/coreapi/src/services/team/case-admin-target.ts': 5,
  // USER_PERMISSION_TARGET_SQL (2026-12-08): is the TARGET of a per-person permission write on the case at all (a row of
  // any status), the same test et_pm_user_override_set makes. The caller's own access is CaseAdminMiddleware's, not this.
  'apps/coreapi/src/services/permission/user-override-target.ts': 1,
  // The audit entry's "old value" read of the TARGET's rows (no access decision).
  'apps/coreapi/src/services/team/team-setup/access-limit-audit.ts': 1,
  // "bHasRow": tells a person made inactive ("revoked") from one never on the case; the decision column is the active one.
  'apps/socket-app/src/events/socket-room-access.ts': 1,
  // bRevoked's "has a row" half (rows in the case, none active): the decision is that no row is active.
  'libs/permissions/src/case-access-limit.ts': 1,
  // OUTSIDE_CALLER_TEAMS_SQL: the clause window ends at its JOIN; both sides carry the active test (team-scope.spec.ts).
  'libs/permissions/src/team-scope.ts': 1,
  // PERSON_TARGET_SQL (Roles and access card, 2026-12-11): is the TARGET of a person permission write or reset on the
  // case at all (any status, as USER_PERMISSION_TARGET_SQL) and does the target hold Case Admin there (any status, as
  // case-admin-target.ts: protected even while inactive). The caller's own access is CaseAdminMiddleware's.
  'apps/coreapi/src/modules/permission/access-card.middleware.ts': 2,
  // People card (2026-12-11), no decision about the caller: CASE_MEMBERSHIP_SQL (et_admin_case_teamsetup removes every
  // row a request leaves out, so rows of any status are sent back), ACCOUNT_SCOPE_SQL (the account lock: an inactive
  // row in another case can become active again), CASE_PEOPLE_SQL x2 (the case's rows for the People list and the
  // other-cases count of the lock) and CASE_FIND_SQL's bMember (already in the case: Add existing adds no second row).
  'apps/coreapi/src/modules/team/people-card.middleware.ts': 5,
};

describe('an inactive team row is no membership (Task 30 R1)', () => {
  it('counts a clause without the active test, and not one with it', () => {
    expect(anyStatusClauses('SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2')).toBe(1);
    expect(anyStatusClauses(`SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."cStatus" = 'A'`)).toBe(0);
    expect(anyStatusClauses(`'... "TeamRelation" tr WHERE tr."nCaseid" = ids.id AND tr."cStatus" = \\'A\\') ...'`)).toBe(0);
    expect(anyStatusClauses('EXISTS (SELECT 1 FROM "TeamRelation" a WHERE x) AND EXISTS (SELECT 1 FROM "TeamRelation" b WHERE b."cStatus" = \'A\')')).toBe(1);
    expect(anyStatusClauses(' * a comment about "TeamRelation"')).toBe(0);
  });

  it('every production SQL reference to "TeamRelation" requires an active row, except the reviewed ones', () => {
    const found: Record<string, number> = {};
    for (const p of sources()) {
      const n = anyStatusClauses(fs.readFileSync(p, 'utf8'));
      if (n) found[rel(p)] = n;
    }
    expect(found).toEqual(REVIEWED);
  });
});
