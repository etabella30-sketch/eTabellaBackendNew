import {
  CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL,
  CASE_ACCESS_CASE_ASSIGNED_SQL,
  CASE_ACCESS_FACT_OWNED_SQL,
  CASE_ACCESS_MEMBERSHIP_BATCH_SQL,
  CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL,
  CASE_ACCESS_SESSION_ASSIGNED_SQL,
  CASE_ACCESS_STATE_BATCH_SQL,
  CASE_OF_REFS_SQL,
} from '@app/permissions';
import { CaseAccessGate } from './case-access-gate';

/*
 * Task 31 fix round 2 (re-review out of scope 3): under the 'case' scope an assignment to SOME session of the case
 * covered the case, so a request naming ANOTHER session of that case (marknav/place copies a line of that session's
 * published transcript) was served. Now every session the request names in a case covered by an assignment must be
 * one the person is assigned to; otherwise the case is not covered (no_access). Members are not asked.
 */
const U = '10000000-0000-4000-8000-000000000001';
const C1 = '20000000-0000-4000-8000-000000000001';
const S_ASSIGNED = '30000000-0000-4000-8000-000000000001'; // C1, assigned to U
const S_OTHER = '30000000-0000-4000-8000-000000000002'; // C1, not assigned to U
const CASE_OF: Record<string, string> = { [S_ASSIGNED]: C1, [S_OTHER]: C1 };

function make(members: string[] = [], failSessions = false) {
  const calls: string[] = [];
  const gate = new CaseAccessGate({
    now: () => 1_000_000,
    query: async (sql, params) => {
      calls.push(sql);
      if (sql === CASE_ACCESS_STATE_BATCH_SQL || sql === CASE_ACCESS_MEMBERSHIP_BATCH_SQL) {
        return (params[1] as string[]).map((id) => ({ nCaseid: id, bMember: members.includes(id), bEnded: false, bRevoked: false }));
      }
      if (sql === CASE_OF_REFS_SQL.session) return (params[0] as string[]).map((id) => ({ nRefid: id, nCaseid: CASE_OF[id] ?? null }));
      if (sql === CASE_ACCESS_SESSION_ASSIGNED_SQL || sql === CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL) {
        if (failSessions) return null;
        return (params[1] as string[]).map((id) => ({ nSesid: id, nCaseid: CASE_OF[id] ?? null, bAssigned: id === S_ASSIGNED, bEnded: false }));
      }
      if (sql === CASE_ACCESS_CASE_ASSIGNED_SQL || sql === CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL) {
        return (params[1] as string[]).map((id) => ({ nCaseid: id, bAssigned: id === C1, bEnded: false }));
      }
      if (sql === CASE_ACCESS_FACT_OWNED_SQL) return [];
      return null;
    },
  });
  return { gate, calls };
}
const user = { userId: U, isAdmin: false };
const OPTS = { noAccess: true, assignment: 'case' as const };

describe("CaseAccessGate 'case' scope: a named session must be the assignee's (Task 31 fix round 2, out of scope 3)", () => {
  it('the case alone, or the case with the assigned session: served (assigned)', async () => {
    expect(await make().gate.check(user, [{ nCaseid: C1 }], OPTS)).toEqual({ kind: 'pass', assigned: true });
    expect(await make().gate.check(user, [{ nCaseid: C1, nSesid: S_ASSIGNED }], OPTS)).toEqual({ kind: 'pass', assigned: true });
  });

  it('marknav/place with another session of the case: no_access', async () => {
    expect(await make().gate.check(user, [{ nCaseid: C1, nSesid: S_OTHER }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('the assigned session and another one together: no_access', async () => {
    expect(await make().gate.check(user, [{ nCaseid: C1, nSesid: S_ASSIGNED }, { nSessionid: S_OTHER }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('the session look-up failing is unavailable (fail closed)', async () => {
    expect(await make([], true).gate.check(user, [{ nCaseid: C1, nSesid: S_OTHER }], OPTS)).toEqual({ kind: 'unavailable' });
  });

  it('a member is unchanged: no session question', async () => {
    const m = make([C1]);
    expect(await m.gate.check(user, [{ nCaseid: C1, nSesid: S_OTHER }], OPTS)).toEqual({ kind: 'pass' });
    expect(m.calls).not.toContain(CASE_ACCESS_SESSION_ASSIGNED_SQL);
    expect(m.calls).not.toContain(CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL);
  });
});
