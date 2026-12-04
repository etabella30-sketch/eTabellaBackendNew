import { CASE_ACCESS_STATE_SQL, CASE_OF_REF_SQL } from '@app/permissions';
import { CaseAccessGate } from './case-access-gate';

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

  it('first ended case wins across two cases', async () => {
    const m = make({ [C2]: { bMember: true, bEnded: true } });
    expect(await m.gate.check(user, [{ nCaseid: C1 }, { jCaseids: [C2] }])).toEqual({ kind: 'ended', nCaseid: C2 });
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

  it('keeps the state cache at or under 10 000 entries', async () => {
    const m = make();
    for (let i = 0; i < 10_001; i++) await m.gate.check(user, [{ nCaseid: uuid(i) }]);
    expect((m.gate as any).stateCache.size).toBeLessThanOrEqual(10_000);
  });

  it('more than 200 distinct refs is unavailable with no query; exactly 200 is checked', async () => {
    const m = make();
    const many = Array.from({ length: 201 }, (_, i) => uuid(i));
    expect(await m.gate.check(user, [{ jCaseids: many }])).toEqual({ kind: 'unavailable' });
    expect(m.calls).toHaveLength(0);
    expect(await m.gate.check(user, [{ jCaseids: many.slice(0, 200) }])).toEqual({ kind: 'pass' });
    expect(stateCalls(m.calls)).toBe(200);
  });
});
