import { CASE_ADMIN_ROLE_ID } from './case-admin';
import { CASE_OBJECTS_ACCESS_SQL, CASE_OBJECTS_CASE_ADMIN_SQL, caseObjectsVerdict } from './case-object-change';

/*
 * Task 21: stopping a pagination job is a Case Admin / platform admin action (owner 2026-12-05). The look-up resolves
 * the job's case the same way as Task 19's, and adds bCaseAdmin: an active (cStatus 'A') TeamRelation row of that
 * case carrying the Case Admin role (CASE_ADMIN_ROLE_ID, case-admin.ts). The verdict with requireCaseAdmin refuses an
 * ordinary member.
 */

const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const J = '11111111-1111-4111-8111-111111111111';

const row = (extra: Record<string, unknown> = {}) =>
  ({ nRefid: J, nCaseid: A, bAdmin: false, bMember: true, bCaseAdmin: false, bEnded: false, ...extra });

describe('case-object-change, Case Admin kinds (Task 21)', () => {
  it('the pagination job resolves its case as Task 19 does, and asks for an active Case Admin row of that case', () => {
    const sql = CASE_OBJECTS_CASE_ADMIN_SQL.paginationTask;
    expect(sql).toContain(`SELECT p."nCaseid" FROM "Paginationtask" p WHERE p."nPtaskid" = i.id LIMIT 1`);
    expect(sql).toContain('FROM unnest($2::uuid[]) AS i(id)');
    expect(sql).toContain(`u."isAdmin" = true`);
    expect(sql).toContain(`tr."nUserid" = $1::uuid AND tr."cStatus" = 'A' AND tr."nRoleid" = '${CASE_ADMIN_ROLE_ID}'::uuid)) AS "bCaseAdmin"`);
    // The ended test never stands alone: only for a resolved case, read beside the membership test.
    expect(sql).toContain(`(t."nCaseid" IS NOT NULL AND public.et_case_access_ended($1::uuid, t."nCaseid")) AS "bEnded"`);
    expect(sql.match(/et_case_access_ended/g)).toHaveLength(1);
    // The Case Admin test sits on the case's own TeamRelation row, never inside the ended function.
    expect(sql).not.toMatch(/et_case_access_ended\([^)]*nRoleid/);
  });

  it('only the pagination job is a Case Admin kind; the Task 19 SQL texts carry no Case Admin column', () => {
    expect(Object.keys(CASE_OBJECTS_CASE_ADMIN_SQL)).toEqual(['paginationTask']);
    for (const sql of Object.values(CASE_OBJECTS_ACCESS_SQL)) expect(sql).not.toContain('bCaseAdmin');
    expect(Object.isFrozen(CASE_OBJECTS_CASE_ADMIN_SQL)).toBe(true);
  });

  it('requireCaseAdmin refuses an ordinary active member and allows an active Case Admin of the case', () => {
    const caseAdmin = { refuseEnded: false, requireCaseAdmin: true } as const;
    expect(caseObjectsVerdict([row()], [J], caseAdmin)).toEqual({ allowed: false, isAdmin: false, cases: [] });
    expect(caseObjectsVerdict([row({ bCaseAdmin: true })], [J], caseAdmin)).toEqual({ allowed: true, isAdmin: false, cases: [A] });
  });

  it('requireCaseAdmin still needs a resolved case and the membership answer; a missing or odd bCaseAdmin refuses', () => {
    const caseAdmin = { refuseEnded: false, requireCaseAdmin: true } as const;
    for (const extra of [
      { bCaseAdmin: true, nCaseid: null },
      { bCaseAdmin: true, bMember: false },
      { bCaseAdmin: undefined },
      { bCaseAdmin: null },
      { bCaseAdmin: 'true' },
    ]) {
      expect({ extra, allowed: caseObjectsVerdict([row(extra)], [J], caseAdmin).allowed }).toEqual({ extra, allowed: false });
    }
    expect(caseObjectsVerdict([], [J], caseAdmin).allowed).toBe(false);
  });

  it('requireCaseAdmin with refuseEnded refuses an ended Case Admin; without it the host decides', () => {
    const ended = row({ bCaseAdmin: true, bEnded: true });
    expect(caseObjectsVerdict([ended], [J], { refuseEnded: true, requireCaseAdmin: true }).allowed).toBe(false);
    expect(caseObjectsVerdict([ended], [J], { refuseEnded: false, requireCaseAdmin: true }).allowed).toBe(true);
  });

  it('a platform admin passes requireCaseAdmin, as it passes membership', () => {
    const admin = row({ bAdmin: true, bMember: false, bCaseAdmin: false });
    expect(caseObjectsVerdict([admin], [J], { refuseEnded: false, requireCaseAdmin: true })).toEqual({ allowed: true, isAdmin: true, cases: [A] });
  });

  it('without requireCaseAdmin the Task 19 rule is unchanged: an ordinary member passes', () => {
    expect(caseObjectsVerdict([row()], [J], { refuseEnded: false }).allowed).toBe(true);
  });
});
