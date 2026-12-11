import {
  CASE_ACCESS_FACT_OWNED_SQL,
  CASE_ACCESS_MEMBERSHIP_BATCH_SQL,
  CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL,
  CASE_ACCESS_SESSION_ASSIGNED_SQL,
  CASE_ACCESS_STATE_BATCH_SQL,
  CASE_OF_REFS_SQL,
} from '@app/permissions';
import { CaseAccessGate } from './case-access-gate';

/*
 * Task 31 fix round 1 (review I1): under the 'session' scope an assigned session covers its case for the session
 * only. Any other child ref of that case in the same request (a document, bundle, section, task, export, upload,
 * presentation) gives no_access; a fact ref passes only when the caller owns it (FactMaster."nUserid", the B1 own-work
 * rule). Members are not asked.
 */
const U = '10000000-0000-4000-8000-000000000001';
const C1 = '20000000-0000-4000-8000-000000000001';
const C2 = '20000000-0000-4000-8000-000000000002';
const S1 = '30000000-0000-4000-8000-000000000001'; // C1, assigned
const D1 = '40000000-0000-4000-8000-000000000001'; // a document of C1
const D2 = '40000000-0000-4000-8000-000000000002'; // a document of C2
const F_OWN = '50000000-0000-4000-8000-000000000001'; // a fact of C1 owned by U
const F_OTHER = '50000000-0000-4000-8000-000000000002'; // a fact of C1 owned by someone else
const T1 = '60000000-0000-4000-8000-000000000001'; // a task of C1

const CASE_OF: Record<string, string> = { [S1]: C1, [D1]: C1, [D2]: C2, [F_OWN]: C1, [F_OTHER]: C1, [T1]: C1 };

function make(members: string[] = [], failOwned = false) {
  const calls: string[] = [];
  const gate = new CaseAccessGate({
    now: () => 1_000_000,
    query: async (sql, params) => {
      calls.push(sql);
      if (sql === CASE_ACCESS_STATE_BATCH_SQL || sql === CASE_ACCESS_MEMBERSHIP_BATCH_SQL) {
        return (params[1] as string[]).map((id) => ({ nCaseid: id, bMember: members.includes(id), bEnded: false, bRevoked: false }));
      }
      for (const kind of ['session', 'bundleDetail', 'fact', 'task'] as const) {
        if (sql === CASE_OF_REFS_SQL[kind]) return (params[0] as string[]).map((id) => ({ nRefid: id, nCaseid: CASE_OF[id] ?? null }));
      }
      if (sql === CASE_ACCESS_SESSION_ASSIGNED_SQL || sql === CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL) {
        return (params[1] as string[]).map((id) => ({ nSesid: id, nCaseid: CASE_OF[id] ?? null, bAssigned: id === S1, bEnded: false }));
      }
      if (sql === CASE_ACCESS_FACT_OWNED_SQL) {
        if (failOwned) return null;
        return (params[1] as string[]).map((id) => ({ nFSid: id, bOwned: id === F_OWN }));
      }
      return null;
    },
  });
  return { gate, calls };
}
const user = { userId: U, isAdmin: false };
const OPTS = { noAccess: true, assignment: 'session' as const };

describe('CaseAccessGate session scope: other refs of the case (Task 31 fix round 1, I1)', () => {
  it('the assigned session alone still passes', async () => {
    expect(await make().gate.check(user, [{ nCaseid: C1, nSesid: S1 }], OPTS)).toEqual({ kind: 'pass', assigned: true });
  });

  it('marknav/all?nSesid=<assigned>&nBundledetailid=<a document of the case> is refused', async () => {
    expect(await make().gate.check(user, [{ nSesid: S1, nBundledetailid: D1 }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('a task of the case next to the assigned session is refused', async () => {
    expect(await make().gate.check(user, [{ nSesid: S1, nTaskid: T1 }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('a fact the caller owns next to the assigned session passes (B1 own work); a fact of someone else is refused', async () => {
    expect(await make().gate.check(user, [{ nSesid: S1, nFSid: F_OWN }], OPTS)).toEqual({ kind: 'pass', assigned: true });
    expect(await make().gate.check(user, [{ nSesid: S1, nFSid: F_OTHER }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('the ownership look-up failing is unavailable (fail closed)', async () => {
    expect(await make([], true).gate.check(user, [{ nSesid: S1, nFSid: F_OWN }], OPTS)).toEqual({ kind: 'unavailable' });
  });

  it('a document of another case is judged by that case (no_access there)', async () => {
    expect(await make().gate.check(user, [{ nSesid: S1, nBundledetailid: D2 }], OPTS)).toEqual({ kind: 'no_access', nCaseid: C2 });
  });

  it('a member is unchanged: no ownership question', async () => {
    const m = make([C1]);
    expect(await m.gate.check(user, [{ nSesid: S1, nBundledetailid: D1, nFSid: F_OTHER }], OPTS)).toEqual({ kind: 'pass' });
    expect(m.calls).not.toContain(CASE_ACCESS_FACT_OWNED_SQL);
  });
});
