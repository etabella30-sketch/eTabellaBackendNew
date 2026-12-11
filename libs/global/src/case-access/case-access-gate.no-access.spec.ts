import {
  CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL,
  CASE_ACCESS_CASE_ASSIGNED_SQL,
  CASE_ACCESS_MEMBERSHIP_BATCH_SQL,
  CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL,
  CASE_ACCESS_SESSION_ASSIGNED_SQL,
  CASE_ACCESS_STATE_BATCH_SQL,
  CASE_OF_REFS_SQL,
} from '@app/permissions';
import { CaseAccessGate } from './case-access-gate';

/*
 * Task 31 (review C2): the `no_access` verdict. A person with no ACTIVE team row in a case (no row, or inactive rows
 * only) is refused when the caller asks for it (`noAccess: true`, the interceptor), unless an assignment covers the
 * case for the route's scope: 'session' = every session the request names in that case is assigned to the person;
 * 'case' = the person is assigned to any undeleted session of the case.
 */

const U = '10000000-0000-4000-8000-000000000001';
const C1 = '20000000-0000-4000-8000-000000000001';
const C2 = '20000000-0000-4000-8000-000000000002';
const S1 = '30000000-0000-4000-8000-000000000001'; // in C1, assigned
const S2 = '30000000-0000-4000-8000-000000000002'; // in C1, not assigned
const S3 = '30000000-0000-4000-8000-000000000003'; // in C2, assigned, ended
const SX = '30000000-0000-4000-8000-0000000000ff'; // deleted / unknown

type State = { bMember: boolean; bEnded: boolean; bRevoked?: boolean };
const SESSIONS: Record<string, { nCaseid: string | null; bAssigned: boolean; bEnded: boolean }> = {
  [S1]: { nCaseid: C1, bAssigned: true, bEnded: false },
  [S2]: { nCaseid: C1, bAssigned: false, bEnded: false },
  [S3]: { nCaseid: C2, bAssigned: true, bEnded: true },
  [SX]: { nCaseid: null, bAssigned: false, bEnded: false },
};

function make(state: Record<string, State>, caseAssigned: Record<string, { bAssigned: boolean; bEnded: boolean }> = {}, fail = false) {
  const calls: string[] = [];
  const gate = new CaseAccessGate({
    now: () => 1_000_000,
    query: async (sql, params) => {
      calls.push(sql);
      if (sql === CASE_ACCESS_STATE_BATCH_SQL || sql === CASE_ACCESS_MEMBERSHIP_BATCH_SQL) {
        return (params[1] as string[]).map((id) => ({ nCaseid: id, bRevoked: false, ...(state[id] ?? { bMember: false, bEnded: false }) }));
      }
      if (sql === CASE_OF_REFS_SQL.session) {
        return (params[0] as string[]).map((id) => ({ nRefid: id, nCaseid: SESSIONS[id]?.nCaseid ?? null }));
      }
      if (sql === CASE_ACCESS_SESSION_ASSIGNED_SQL || sql === CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL) {
        if (fail) return null;
        return (params[1] as string[]).map((id) => {
          const s = SESSIONS[id] ?? { nCaseid: null, bAssigned: false, bEnded: false };
          return { nSesid: id, ...s, bEnded: sql === CASE_ACCESS_SESSION_ASSIGNED_SQL ? s.bEnded : false };
        });
      }
      if (sql === CASE_ACCESS_CASE_ASSIGNED_SQL || sql === CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL) {
        if (fail) return null;
        return (params[1] as string[]).map((id) => {
          const a = caseAssigned[id] ?? { bAssigned: false, bEnded: false };
          return { nCaseid: id, ...a, bEnded: sql === CASE_ACCESS_CASE_ASSIGNED_SQL ? a.bEnded : false };
        });
      }
      return null;
    },
  });
  return { gate, calls };
}
const user = { userId: U, isAdmin: false };
const NO_ROW: State = { bMember: false, bEnded: false };
const INACTIVE: State = { bMember: false, bEnded: false, bRevoked: true };
const MEMBER: State = { bMember: true, bEnded: false };

describe('CaseAccessGate no_access (Task 31)', () => {
  it('without noAccess a person with no row still passes (the helpers keep their answer)', async () => {
    const m = make({ [C1]: NO_ROW });
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'pass' });
  });

  it('with noAccess a person with no row is refused, switch on and off', async () => {
    const m = make({ [C1]: NO_ROW });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { noAccess: true })).toEqual({ kind: 'no_access', nCaseid: C1 });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { noAccess: true, limit: false })).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  it('an inactive-only person stays revoked; a member passes; an admin passes with no query', async () => {
    const m = make({ [C1]: INACTIVE, [C2]: MEMBER });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { noAccess: true })).toEqual({ kind: 'revoked', nCaseid: C1 });
    expect(await m.gate.check(user, [{ nCaseid: C2 }], { noAccess: true })).toEqual({ kind: 'pass' });
    const a = make({ [C1]: NO_ROW });
    expect(await a.gate.check({ userId: U, isAdmin: true }, [{ nCaseid: C1 }], { noAccess: true })).toEqual({ kind: 'pass' });
    expect(a.calls).toHaveLength(0);
  });

  it('a child ref (session) of a case the person is not in is refused', async () => {
    const m = make({ [C1]: NO_ROW });
    expect(await m.gate.check(user, [{ nSesid: S2 }], { noAccess: true })).toEqual({ kind: 'no_access', nCaseid: C1 });
  });

  describe("scope 'session'", () => {
    it('passes a person assigned to the session the request names (no row, and inactive)', async () => {
      for (const s of [NO_ROW, INACTIVE]) {
        const m = make({ [C1]: s });
        expect(await m.gate.check(user, [{ nCaseid: C1, nSesid: S1 }], { noAccess: true, assignment: 'session' })).toEqual({ kind: 'pass', assigned: true });
        expect(await m.gate.check(user, [{ nSesid: S1 }], { noAccess: true, assignment: 'session', limit: false })).toEqual({ kind: 'pass', assigned: true });
      }
    });

    it('refuses when the named session is not theirs, when no session is named, or the session is of another case', async () => {
      const m = make({ [C1]: NO_ROW, [C2]: NO_ROW });
      expect(await m.gate.check(user, [{ nCaseid: C1, nSesid: S2 }], { noAccess: true, assignment: 'session' })).toEqual({ kind: 'no_access', nCaseid: C1 });
      expect(await m.gate.check(user, [{ nCaseid: C1 }], { noAccess: true, assignment: 'session' })).toEqual({ kind: 'no_access', nCaseid: C1 });
      // S3 is assigned but belongs to C2: it does not open C1
      expect(await m.gate.check(user, [{ nCaseid: C1, nSesid: S3 }], { noAccess: true, assignment: 'session', limit: false })).toEqual({ kind: 'no_access', nCaseid: C1 });
      // a deleted / unknown session opens nothing
      expect(await m.gate.check(user, [{ nCaseid: C1, nSesid: SX }], { noAccess: true, assignment: 'session' })).toEqual({ kind: 'no_access', nCaseid: C1 });
    });

    it('every named session of the case must be assigned (one foreign session refuses)', async () => {
      const m = make({ [C1]: NO_ROW });
      expect(await m.gate.check(user, [{ nSesid: [S1, S2] }], { noAccess: true, assignment: 'session' })).toEqual({ kind: 'no_access', nCaseid: C1 });
    });

    it('with the limit on, an ended assignment is ended; with it off it passes', async () => {
      const m = make({ [C2]: NO_ROW });
      expect(await m.gate.check(user, [{ nSesid: S3 }], { noAccess: true, assignment: 'session' })).toEqual({ kind: 'ended', nCaseid: C2 });
      expect(await m.gate.check(user, [{ nSesid: S3 }], { noAccess: true, assignment: 'session', limit: false })).toEqual({ kind: 'pass', assigned: true });
      expect(m.calls).toContain(CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL);
    });

    it('a member is never asked about assignments', async () => {
      const m = make({ [C1]: MEMBER });
      expect(await m.gate.check(user, [{ nSesid: S2 }], { noAccess: true, assignment: 'session' })).toEqual({ kind: 'pass' });
      expect(m.calls).not.toContain(CASE_ACCESS_SESSION_ASSIGNED_SQL);
    });

    it('a failed assignment look-up is unavailable', async () => {
      const m = make({ [C1]: NO_ROW }, {}, true);
      expect(await m.gate.check(user, [{ nSesid: S1 }], { noAccess: true, assignment: 'session' })).toEqual({ kind: 'unavailable' });
    });
  });

  describe("scope 'case'", () => {
    it('passes a person assigned to a session of the case; refuses one who is not', async () => {
      const m = make({ [C1]: NO_ROW, [C2]: INACTIVE }, { [C1]: { bAssigned: true, bEnded: false } });
      expect(await m.gate.check(user, [{ nCaseid: C1 }], { noAccess: true, assignment: 'case' })).toEqual({ kind: 'pass', assigned: true });
      expect(await m.gate.check(user, [{ nCaseid: C2 }], { noAccess: true, assignment: 'case' })).toEqual({ kind: 'revoked', nCaseid: C2 });
    });

    it('an ended assignment is ended with the limit on, a pass with it off', async () => {
      const m = make({ [C1]: NO_ROW }, { [C1]: { bAssigned: true, bEnded: true } });
      expect(await m.gate.check(user, [{ nCaseid: C1 }], { noAccess: true, assignment: 'case' })).toEqual({ kind: 'ended', nCaseid: C1 });
      expect(await m.gate.check(user, [{ nCaseid: C1 }], { noAccess: true, assignment: 'case', limit: false })).toEqual({ kind: 'pass', assigned: true });
    });

    it('a failed look-up is unavailable', async () => {
      const m = make({ [C1]: NO_ROW }, {}, true);
      expect(await m.gate.check(user, [{ nCaseid: C1 }], { noAccess: true, assignment: 'case' })).toEqual({ kind: 'unavailable' });
    });
  });
});
