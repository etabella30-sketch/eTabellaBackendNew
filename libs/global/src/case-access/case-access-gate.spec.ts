import { CASE_ACCESS_STATE_SQL, CASE_OF_REF_SQL } from '@app/permissions';
import { CaseAccessGate, CASE_ACCESS_CACHE_MAX } from './case-access-gate';

const U = '10000000-0000-4000-8000-000000000001';
const C1 = '20000000-0000-4000-8000-000000000001';
const C2 = '20000000-0000-4000-8000-000000000002';
const SESSION = '30000000-0000-4000-8000-000000000001';
const uuid = (n: number) => `40000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

function make(state: Record<string, { bMember: boolean; bEnded: boolean } | null> = {}, children: Record<string, string | null> = {}) {
  const calls: { sql: string; params: readonly unknown[] }[] = [];
  let t = 1_000_000;
  const gate = new CaseAccessGate({
    now: () => t,
    query: async (sql, params) => {
      calls.push({ sql, params });
      if (sql === CASE_ACCESS_STATE_SQL) {
        const k = String(params[1]);
        const s = k in state ? state[k] : { bMember: true, bEnded: false };
        return s === null ? null : [s];
      }
      const c = children[String(params[0])];
      if (c === undefined) return [];
      return c === null ? null : [{ nCaseid: c }];
    },
  });
  return { gate, calls, advance: (ms: number) => { t += ms; }, state, children };
}
const user = { userId: U, isAdmin: false };
const stateCalls = (calls: { sql: string }[]) => calls.filter(c => c.sql === CASE_ACCESS_STATE_SQL).length;

describe('CaseAccessGate', () => {
  it('passes admin, no user and no refs without a query', async () => {
    const m = make();
    expect(await m.gate.check({ userId: U, isAdmin: true }, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
    expect(await m.gate.check({ userId: null, isAdmin: false }, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
    expect(await m.gate.check(user, [{ x: 1 }, null])).toEqual({ kind: 'pass' });
    expect(m.calls).toHaveLength(0);
  });

  it('refuses an ended case, passes a live one and a non-member', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true }, [C2]: { bMember: false, bEnded: true } });
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
    expect(await m.gate.check(user, [{ nCaseid: C2 }])).toEqual({ kind: 'pass' });
    const live = make();
    expect(await live.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
  });

  it('resolves a child ref to its case; ignores a child with no row', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true } }, { [SESSION]: C1 });
    expect(await m.gate.check(user, [{ nSesid: SESSION }])).toEqual({ kind: 'ended', nCaseid: C1 });
    expect(m.calls[0].sql).toBe(CASE_OF_REF_SQL.session);
    const none = make();
    expect(await none.gate.check(user, [{ nSesid: SESSION }])).toEqual({ kind: 'pass' });
    expect(stateCalls(none.calls)).toBe(0);
  });

  it('a failed child look-up is unavailable and not cached', async () => {
    const m = make({}, { [SESSION]: null });
    expect(await m.gate.check(user, [{ nSesid: SESSION }])).toEqual({ kind: 'unavailable' });
    await m.gate.check(user, [{ nSesid: SESSION }]);
    expect(m.calls).toHaveLength(2);
  });

  it('first ended case in ref order wins when two are ended', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true }, [C2]: { bMember: true, bEnded: true } });
    expect(await m.gate.check(user, [{ jCaseids: [C1, C2] }])).toEqual({ kind: 'ended', nCaseid: C1 });
    expect(await m.gate.check(user, [{ jCaseids: [C2, C1] }])).toEqual({ kind: 'ended', nCaseid: C2 });
  });

  it('a case in an array, braced or JSON text is gated like a plain one', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true } });
    expect(await m.gate.check(user, [{ nCaseid: [C1] }])).toEqual({ kind: 'ended', nCaseid: C1 });
    expect(await m.gate.check(user, [{ nCaseid: `{${C1.toUpperCase()}}` }])).toEqual({ kind: 'ended', nCaseid: C1 });
    expect(await m.gate.check(user, [{ jCaseids: JSON.stringify([C1]) }])).toEqual({ kind: 'ended', nCaseid: C1 });
  });

  it('an upper-case id hits the cache of the lower-case one; forget takes upper-case input', async () => {
    const m = make();
    await m.gate.check(user, [{ nCaseid: C1 }]);
    await m.gate.check({ userId: U.toUpperCase(), isAdmin: false }, [{ nCaseid: C1.toUpperCase() }]);
    expect(stateCalls(m.calls)).toBe(1);
    m.gate.forget(U.toUpperCase(), C1.toUpperCase());
    await m.gate.check(user, [{ nCaseid: C1 }]);
    expect(stateCalls(m.calls)).toBe(2);
  });

  it('a clock stepped backwards counts as expired', async () => {
    const m = make();
    await m.gate.check(user, [{ nCaseid: C1 }]);
    m.advance(-1);
    await m.gate.check(user, [{ nCaseid: C1 }]);
    expect(stateCalls(m.calls)).toBe(2);
  });

  it('caches the state 60 000 ms: 59 999 hit, 60 000 miss', async () => {
    const m = make();
    await m.gate.check(user, [{ nCaseid: C1 }]);
    m.advance(59_999);
    await m.gate.check(user, [{ nCaseid: C1 }]);
    expect(stateCalls(m.calls)).toBe(1);
    m.advance(1);
    await m.gate.check(user, [{ nCaseid: C1 }]);
    expect(stateCalls(m.calls)).toBe(2);
  });

  it('caches the child look-up 600 000 ms', async () => {
    const m = make({}, { [SESSION]: C1 });
    const childCalls = () => m.calls.filter(c => c.sql === CASE_OF_REF_SQL.session).length;
    await m.gate.check(user, [{ nSesid: SESSION }]);
    m.advance(599_999);
    await m.gate.check(user, [{ nSesid: SESSION }]);
    expect(childCalls()).toBe(1);
    m.advance(1);
    await m.gate.check(user, [{ nSesid: SESSION }]);
    expect(childCalls()).toBe(2);
  });

  it('a failed state query is unavailable and nothing is cached', async () => {
    const m = make({ [C1]: null });
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'unavailable' });
    m.state[C1] = { bMember: true, bEnded: true };
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
    expect(stateCalls(m.calls)).toBe(2);
  });

  it('forget makes the next call query again with the new answer', async () => {
    const m = make();
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
    m.state[C1] = { bMember: true, bEnded: true };
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
    m.gate.forget(U, C1);
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
  });

  it('at the cap evicts the oldest entry and keeps the fresh ones', async () => {
    const m = make();
    for (let i = 0; i < CASE_ACCESS_CACHE_MAX; i++) { await m.gate.check(user, [{ nCaseid: uuid(i) }]); m.advance(1); }
    await m.gate.check(user, [{ nCaseid: uuid(CASE_ACCESS_CACHE_MAX) }]); // evicts uuid(0)
    const before = stateCalls(m.calls);
    await m.gate.check(user, [{ nCaseid: uuid(1) }]);
    expect(stateCalls(m.calls)).toBe(before); // still cached
    await m.gate.check(user, [{ nCaseid: uuid(0) }]);
    expect(stateCalls(m.calls)).toBe(before + 1); // gone
  });

  it('at the cap sweeps expired entries first (map size drops)', async () => {
    const m = make();
    for (let i = 0; i < CASE_ACCESS_CACHE_MAX - 1; i++) await m.gate.check(user, [{ nCaseid: uuid(i) }]);
    m.advance(59_000);
    await m.gate.check(user, [{ nCaseid: uuid(50_000) }]); // fresh, the 10 000th
    expect(m.gate.size.state).toBe(CASE_ACCESS_CACHE_MAX);
    m.advance(1_000); // the first 9 999 are expired, 50 000 is 1 s old
    await m.gate.check(user, [{ nCaseid: uuid(50_001) }]);
    expect(m.gate.size.state).toBe(2);
  });

  it('an array over 500 elements is unavailable with no query, even with an ended case last', async () => {
    const m = make({ [C2]: { bMember: true, bEnded: true } });
    const ok = Array.from({ length: 500 }, () => C1);
    expect(await m.gate.check(user, [{ jCaseids: [...ok, C2] }])).toEqual({ kind: 'unavailable' });
    expect(await m.gate.check(user, [{ jCaseids: JSON.stringify([...ok, C2]) }])).toEqual({ kind: 'unavailable' });
    expect(m.calls).toHaveLength(0);
    expect(await m.gate.check({ userId: U, isAdmin: true }, [{ jCaseids: [...ok, C2] }])).toEqual({ kind: 'pass' });
  });

  it('more than 200 distinct refs is unavailable with no query; exactly 200 is checked', async () => {
    const m = make();
    const many = Array.from({ length: 201 }, (_, i) => uuid(i));
    expect(await m.gate.check(user, [{ jCaseids: many }])).toEqual({ kind: 'unavailable' });
    expect(m.calls).toHaveLength(0);
    expect(await m.gate.check(user, [{ jCaseids: many.slice(0, 200) }])).toEqual({ kind: 'pass' });
    expect(stateCalls(m.calls)).toBe(200);
  });

  describe('cache churn (security review S3)', () => {
    it('a not-a-member answer is not kept (the next request asks again); pass and ended are kept for the TTL', async () => {
      const m = make({ [C1]: { bMember: true, bEnded: true }, [C2]: { bMember: false, bEnded: false }, [uuid(7)]: { bMember: false, bEnded: true } });
      const LIVE = uuid(8); // default: member, not ended
      for (let round = 0; round < 2; round++) {
        expect(await m.gate.check(user, [{ nCaseid: C2 }])).toEqual({ kind: 'pass' });
        expect(await m.gate.check(user, [{ nCaseid: uuid(7) }])).toEqual({ kind: 'pass' });
        expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
        expect(await m.gate.check(user, [{ nCaseid: LIVE }])).toEqual({ kind: 'pass' });
      }
      const asked = (id: string) => m.calls.filter(c => c.sql === CASE_ACCESS_STATE_SQL && c.params[1] === id).length;
      expect([asked(C2), asked(uuid(7)), asked(C1), asked(LIVE)]).toEqual([2, 2, 1, 1]);
      expect(m.gate.size.state).toBe(2);
    });

    it('random case ids of a non-member do not push real answers out of a full cache', async () => {
      const m = make();
      for (let i = 0; i < CASE_ACCESS_CACHE_MAX; i++) await m.gate.check(user, [{ nCaseid: uuid(i) }]);
      for (let i = 0; i < 50; i++) {
        const stranger = uuid(100_000 + i);
        m.state[stranger] = { bMember: false, bEnded: false };
        await m.gate.check(user, [{ nCaseid: stranger }]);
      }
      expect(m.gate.size.state).toBe(CASE_ACCESS_CACHE_MAX);
      const before = stateCalls(m.calls);
      await m.gate.check(user, [{ jCaseids: [uuid(0), uuid(1), uuid(49)] }]);
      expect(stateCalls(m.calls)).toBe(before); // the oldest real answers are still served
    });

    it('at the cap one more entry evicts exactly the oldest, without a scan of the rest; expired entries are never served', async () => {
      const m = make();
      m.advance(100);
      await m.gate.check(user, [{ nCaseid: uuid(0) }]); // the oldest inserted entry
      m.advance(-100); // the clock steps back, so every later entry is older by the clock than the first
      for (let i = 1; i < CASE_ACCESS_CACHE_MAX; i++) await m.gate.check(user, [{ nCaseid: uuid(i) }]);
      expect(m.gate.size.state).toBe(CASE_ACCESS_CACHE_MAX);
      m.advance(100 + 59_999); // uuid(0) is 59 999 ms old (fresh); every other entry has expired

      await m.gate.check(user, [{ nCaseid: uuid(CASE_ACCESS_CACHE_MAX) }]);
      expect(m.gate.size.state).toBe(CASE_ACCESS_CACHE_MAX); // one out, one in: the expired entries behind a fresh head were not visited
      const before = stateCalls(m.calls);
      await m.gate.check(user, [{ nCaseid: uuid(CASE_ACCESS_CACHE_MAX) }]);
      expect(stateCalls(m.calls)).toBe(before); // the new entry is served
      await m.gate.check(user, [{ nCaseid: uuid(0) }]);
      expect(stateCalls(m.calls)).toBe(before + 1); // the oldest inserted is the one that went
      await m.gate.check(user, [{ nCaseid: uuid(5_000) }]);
      expect(stateCalls(m.calls)).toBe(before + 2); // expired: asked again, never served
    });
  });
});
