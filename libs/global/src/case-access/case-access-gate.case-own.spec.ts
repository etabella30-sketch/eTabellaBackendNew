import {
  CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL,
  CASE_ACCESS_CASE_ASSIGNED_SQL,
  CASE_ACCESS_FACT_OWNED_SQL,
  CASE_ACCESS_MEMBERSHIP_BATCH_SQL,
  CASE_ACCESS_STATE_BATCH_SQL,
  CASE_ACCESS_TASK_OWNED_SQL,
  CASE_OF_REFS_SQL,
} from '@app/permissions';
import { CaseAccessGate } from './case-access-gate';

/*
 * Task 31 fix round 1 (review I2, rulings Q1 / Q3): under the 'case' scope a person with no active team row passes on
 * owner + assignment only (B2). A FACT or task ref of that case must be the caller's own: a FACT or task that only
 * reaches them because it was SHARED with them is no_access (comments, factsheet writes, fact updates, task routes).
 * A pass that came from an assignment says so (`assigned: true`), so list routes can drop shared rows.
 */
const U = '10000000-0000-4000-8000-000000000001';
const C1 = '20000000-0000-4000-8000-000000000001';
const F_OWN = '50000000-0000-4000-8000-000000000001';
const F_SHARED = '50000000-0000-4000-8000-000000000002';
const T_OWN = '60000000-0000-4000-8000-000000000001';
const T_SHARED = '60000000-0000-4000-8000-000000000002';
const CASE_OF: Record<string, string> = { [F_OWN]: C1, [F_SHARED]: C1, [T_OWN]: C1, [T_SHARED]: C1 };

function make(members: string[] = [], assigned = true) {
  const calls: string[] = [];
  const gate = new CaseAccessGate({
    now: () => 1_000_000,
    query: async (sql, params) => {
      calls.push(sql);
      if (sql === CASE_ACCESS_STATE_BATCH_SQL || sql === CASE_ACCESS_MEMBERSHIP_BATCH_SQL) {
        return (params[1] as string[]).map((id) => ({ nCaseid: id, bMember: members.includes(id), bEnded: false, bRevoked: false }));
      }
      if (sql === CASE_OF_REFS_SQL.fact || sql === CASE_OF_REFS_SQL.task) {
        return (params[0] as string[]).map((id) => ({ nRefid: id, nCaseid: CASE_OF[id] ?? null }));
      }
      if (sql === CASE_ACCESS_CASE_ASSIGNED_SQL || sql === CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL) {
        return (params[1] as string[]).map((id) => ({ nCaseid: id, bAssigned: assigned, bEnded: false }));
      }
      if (sql === CASE_ACCESS_FACT_OWNED_SQL) return (params[1] as string[]).map((id) => ({ nFSid: id, bOwned: id === F_OWN }));
      if (sql === CASE_ACCESS_TASK_OWNED_SQL) return (params[1] as string[]).map((id) => ({ nTaskid: id, bOwned: id === T_OWN }));
      return null;
    },
  });
  return { gate, calls };
}
const user = { userId: U, isAdmin: false };
const OPTS = { noAccess: true, assignment: 'case' as const };

describe('CaseAccessGate case scope: own rows only for a non-member (Task 31 fix round 1, I2)', () => {
  it('an assignee is served their own FACT (comments, factsheet save) and refused one shared with them', async () => {
    expect(await make().gate.check(user, [{ nFSid: F_OWN }], OPTS)).toEqual({ kind: 'pass', assigned: true });
    expect(await make().gate.check(user, [{ nFSid: F_SHARED }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('an assignee is served their own task and refused one shared with them', async () => {
    expect(await make().gate.check(user, [{ nTaskid: T_OWN }], OPTS)).toEqual({ kind: 'pass', assigned: true });
    expect(await make().gate.check(user, [{ nTaskid: T_SHARED, nFSid: F_OWN }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('a case-only request of an assignee passes, marked assigned (the list routes drop shared rows)', async () => {
    expect(await make().gate.check(user, [{ nCaseid: C1 }], OPTS)).toEqual({ kind: 'pass', assigned: true });
  });

  it('no assignment: no_access whatever is owned', async () => {
    expect(await make([], false).gate.check(user, [{ nFSid: F_OWN }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('a member is unchanged: shared rows pass, no ownership question, no assigned mark', async () => {
    const m = make([C1]);
    expect(await m.gate.check(user, [{ nFSid: F_SHARED, nTaskid: T_SHARED }], OPTS)).toEqual({ kind: 'pass' });
    expect(m.calls).not.toContain(CASE_ACCESS_FACT_OWNED_SQL);
    expect(m.calls).not.toContain(CASE_ACCESS_TASK_OWNED_SQL);
  });
});
