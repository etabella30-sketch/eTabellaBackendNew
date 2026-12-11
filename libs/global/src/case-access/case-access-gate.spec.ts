import { CASE_ACCESS_MEMBERSHIP_BATCH_SQL, CASE_ACCESS_STATE_BATCH_SQL, CASE_OF_REFS_SQL } from '@app/permissions';
import { CaseAccessGate, CASE_ACCESS_CACHE_MAX, CASE_ACCESS_ENDED_TTL_MS, CASE_ACCESS_STATE_CACHE_MS } from './case-access-gate';

const U = '10000000-0000-4000-8000-000000000001';
const C1 = '20000000-0000-4000-8000-000000000001';
const C2 = '20000000-0000-4000-8000-000000000002';
const SESSION = '30000000-0000-4000-8000-000000000001';
const uuid = (n: number) => `40000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

function make(state: Record<string, { bMember: boolean; bEnded: boolean; bRevoked?: boolean } | null> = {}, children: Record<string, string | null> = {}) {
  const calls: { sql: string; params: readonly unknown[] }[] = [];
  let t = 1_000_000;
  const gate = new CaseAccessGate({
    now: () => t,
    // Answers the batch queries as PostgreSQL does: one row per element of the id array, in its order (a child with no
    // row: nCaseid null, the LEFT JOIN LATERAL). A null entry for any element = the whole query failed.
    query: async (sql, params) => {
      calls.push({ sql, params });
      if (sql === CASE_ACCESS_STATE_BATCH_SQL || sql === CASE_ACCESS_MEMBERSHIP_BATCH_SQL) {
        const rows: Record<string, unknown>[] = [];
        for (const id of params[1] as string[]) {
          const s = id in state ? state[id] : { bMember: true, bEnded: false };
          if (s === null) return null;
          // The membership-only text (Task 30 fix round 1, I1) never reads the limit: bEnded is the constant false.
          rows.push({ nCaseid: id, bRevoked: false, ...s, ...(sql === CASE_ACCESS_MEMBERSHIP_BATCH_SQL ? { bEnded: false } : {}) });
        }
        return rows;
      }
      if ((Object.values(CASE_OF_REFS_SQL) as string[]).includes(sql)) {
        const rows: Record<string, unknown>[] = [];
        for (const id of params[0] as string[]) {
          const c = children[id];
          if (c === null) return null;
          rows.push({ nRefid: id, nCaseid: c === undefined ? null : c });
        }
        return rows;
      }
      return null;
    },
  });
  return { gate, calls, advance: (ms: number) => { t += ms; }, state, children };
}
const user = { userId: U, isAdmin: false };
const stateCalls = (calls: { sql: string }[]) => calls.filter(c => c.sql === CASE_ACCESS_STATE_BATCH_SQL || c.sql === CASE_ACCESS_MEMBERSHIP_BATCH_SQL).length;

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
    expect(m.calls[0].sql).toBe(CASE_OF_REFS_SQL.session);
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
    const childCalls = () => m.calls.filter(c => c.sql === CASE_OF_REFS_SQL.session).length;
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
    expect(stateCalls(m.calls)).toBe(1);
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
      const asked = (id: string) => m.calls.filter(c => c.sql === CASE_ACCESS_STATE_BATCH_SQL && (c.params[1] as string[]).includes(id)).length;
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

  describe('an ended answer is kept 5 s, a pass 60 s (task 14 H1: a cleared limit is seen by every process within 5 s)', () => {
    const ENDED = { bMember: true, bEnded: true };
    const asked = (m: ReturnType<typeof make>, id: string) =>
      m.calls.filter(c => c.sql === CASE_ACCESS_STATE_BATCH_SQL && (c.params[1] as string[]).includes(id)).length;

    it('the two TTLs are exported: ended 5 000 ms, pass 60 000 ms', () => {
      expect(CASE_ACCESS_ENDED_TTL_MS).toBe(5_000);
      expect(CASE_ACCESS_STATE_CACHE_MS).toBe(60_000);
    });

    it('an ended answer: 4 999 ms served from the cache with no query, 5 000 ms asked again', async () => {
      const m = make({ [C1]: ENDED });
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
      m.advance(4_999);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
      expect(stateCalls(m.calls)).toBe(1);
      m.advance(1);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
      expect(stateCalls(m.calls)).toBe(2);
    });

    it('a pass cached beside an ended answer keeps its 60 000 ms: 59 999 hit, 60 000 asked again', async () => {
      const m = make({ [C1]: ENDED }); // C2: member, not ended
      expect(await m.gate.check(user, [{ jCaseids: [C1, C2] }])).toEqual({ kind: 'ended', nCaseid: C1 });
      m.advance(5_000);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
      expect(await m.gate.check(user, [{ nCaseid: C2 }])).toEqual({ kind: 'pass' });
      expect([asked(m, C1), asked(m, C2)]).toEqual([2, 1]);
      m.advance(54_999); // C2 is 59 999 ms old
      expect(await m.gate.check(user, [{ nCaseid: C2 }])).toEqual({ kind: 'pass' });
      expect(asked(m, C2)).toBe(1);
      m.advance(1);
      expect(await m.gate.check(user, [{ nCaseid: C2 }])).toEqual({ kind: 'pass' });
      expect(asked(m, C2)).toBe(2);
    });

    it('a cleared limit: after 5 000 ms the re-query says pass, and that pass is kept the full 60 000 ms', async () => {
      const m = make({ [C1]: ENDED });
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
      m.state[C1] = { bMember: true, bEnded: false }; // the admin clears the limit; this process is not told
      m.advance(5_000);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
      expect(stateCalls(m.calls)).toBe(2);
      m.advance(59_999);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
      expect(stateCalls(m.calls)).toBe(2);
      m.advance(1);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
      expect(stateCalls(m.calls)).toBe(3);
    });

    it('at the cap, expired ended answers at the front are trimmed by their own TTL (map size drops)', async () => {
      const m = make({ [C1]: ENDED, [C2]: ENDED });
      await m.gate.check(user, [{ nCaseid: C1 }]);
      await m.gate.check(user, [{ nCaseid: C2 }]);
      for (let i = 2; i < CASE_ACCESS_CACHE_MAX; i++) await m.gate.check(user, [{ nCaseid: uuid(i) }]);
      expect(m.gate.size.state).toBe(CASE_ACCESS_CACHE_MAX);
      m.advance(5_000); // C1 and C2 have expired, every pass is 5 s old
      await m.gate.check(user, [{ nCaseid: uuid(CASE_ACCESS_CACHE_MAX) }]);
      expect(m.gate.size.state).toBe(CASE_ACCESS_CACHE_MAX - 1); // both ended answers went, no pass was evicted
      const before = stateCalls(m.calls);
      await m.gate.check(user, [{ jCaseids: [uuid(2), uuid(3)] }]);
      expect(stateCalls(m.calls)).toBe(before);
    });

    it('an expired ended answer the trim did not reach (behind a fresh pass) is never served', async () => {
      const m = make({ [C1]: ENDED, [C2]: ENDED });
      await m.gate.check(user, [{ nCaseid: uuid(0) }]); // a pass at the front: fresh for 60 s
      await m.gate.check(user, [{ nCaseid: C1 }]);
      await m.gate.check(user, [{ nCaseid: C2 }]);
      for (let i = 3; i < CASE_ACCESS_CACHE_MAX; i++) await m.gate.check(user, [{ nCaseid: uuid(i) }]);
      expect(m.gate.size.state).toBe(CASE_ACCESS_CACHE_MAX);
      m.advance(5_000);
      await m.gate.check(user, [{ nCaseid: uuid(CASE_ACCESS_CACHE_MAX) }]);
      // The trim stopped at the fresh pass at the front, and only that oldest entry made room: both expired ended
      // answers are still in the map.
      expect(m.gate.size.state).toBe(CASE_ACCESS_CACHE_MAX);
      m.state[C1] = { bMember: true, bEnded: false };
      const before = stateCalls(m.calls);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'pass' });
      expect(await m.gate.check(user, [{ nCaseid: C2 }])).toEqual({ kind: 'ended', nCaseid: C2 });
      expect(stateCalls(m.calls)).toBe(before + 2);
    });
  });

  describe('one query per request (security review S3 item 1)', () => {
    const SESSION2 = '30000000-0000-4000-8000-000000000002';
    const FACT = '50000000-0000-4000-8000-000000000001';
    const DETAIL = '60000000-0000-4000-8000-000000000001';
    /** A gate whose every query answers `answer(sql, params)`, with the calls recorded. */
    function scripted(answer: (sql: string, params: readonly unknown[]) => readonly Record<string, unknown>[] | null) {
      const calls: { sql: string; params: readonly unknown[] }[] = [];
      const gate = new CaseAccessGate({ now: () => 1_000_000, query: async (sql, params) => { calls.push({ sql, params }); return answer(sql, params); } });
      return { gate, calls };
    }
    const row = (nCaseid: string, bMember: unknown = true, bEnded: unknown = false, bRevoked: unknown = false) => ({ nCaseid, bMember, bEnded, bRevoked });

    it('200 distinct uncached case ids: exactly one query, the ids as one bound array', async () => {
      const m = make();
      const many = Array.from({ length: 200 }, (_, i) => uuid(i));
      expect(await m.gate.check(user, [{ jCaseids: many }])).toEqual({ kind: 'pass' });
      expect(m.calls).toEqual([{ sql: CASE_ACCESS_STATE_BATCH_SQL, params: [U, many] }]);
    });

    it('cached and uncached together: one query naming only the uncached ids', async () => {
      const m = make();
      await m.gate.check(user, [{ nCaseid: C1 }]);
      const before = m.calls.length;
      expect(await m.gate.check(user, [{ jCaseids: [C1, C2, uuid(1)] }])).toEqual({ kind: 'pass' });
      expect(m.calls.slice(before)).toEqual([{ sql: CASE_ACCESS_STATE_BATCH_SQL, params: [U, [C2, uuid(1)]] }]);
    });

    it('a failed batch: every ref in it is unavailable, nothing is cached, the next request asks again', async () => {
      const m = make({ [C1]: { bMember: true, bEnded: true }, [C2]: null });
      expect(await m.gate.check(user, [{ jCaseids: [C1, C2] }])).toEqual({ kind: 'unavailable' });
      expect(m.gate.size.state).toBe(0);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
      expect(stateCalls(m.calls)).toBe(2);
    });

    it.each([
      ['fewer rows than ids', [row(C1)]],
      ['more rows than ids', [row(C1), row(C2), row(uuid(1))]],
      ['rows in another order than the ids', [row(C2), row(C1)]],
      ['a non-boolean bMember', [row(C1), row(C2, 'true')]],
      ['a non-boolean bEnded', [row(C1), row(C2, true, null)]],
      ['a missing flag', [row(C1), { nCaseid: C2, bMember: true }]],
      ['a non-boolean bRevoked (Task 30)', [row(C1), row(C2, false, false, 'true')]],
      ['a missing bRevoked (Task 30)', [row(C1), { nCaseid: C2, bMember: true, bEnded: false }]],
    ])('%s: every ref of the batch is unavailable and nothing is cached (the whole batch: the stricter choice)', async (_name, rows) => {
      const s = scripted(() => rows);
      expect(await s.gate.check(user, [{ jCaseids: [C1, C2] }])).toEqual({ kind: 'unavailable' });
      expect(s.gate.size.state).toBe(0);
      expect(s.calls).toHaveLength(1);
    });

    it('a row without nCaseid is read by its position', async () => {
      const s = scripted(() => [{ bMember: true, bEnded: true, bRevoked: false }]);
      expect(await s.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
    });

    it('a case named several times in one request is asked once and answered for each ref', async () => {
      const m = make({ [C2]: { bMember: true, bEnded: true } }, { [SESSION]: C2 });
      expect(await m.gate.check(user, [{ jCaseids: [C1, C2], nSesid: SESSION }, { nCaseid: C1 }, { nCaseid: C2 }])).toEqual({ kind: 'ended', nCaseid: C2 });
      expect(m.calls.filter(c => c.sql === CASE_ACCESS_STATE_BATCH_SQL).map(c => c.params)).toEqual([[U, [C1, C2]]]);
    });

    it('ids that differ only in letter case are one case, as before', async () => {
      const m = make({ [C1]: { bMember: true, bEnded: true } }, { [FACT]: C1.toUpperCase() });
      expect(await m.gate.check(user, [{ jCaseids: [C1.toUpperCase()], nFSid: FACT }, { nCaseid: `{${C1.toUpperCase()}}` }])).toEqual({ kind: 'ended', nCaseid: C1 });
      expect(m.calls.filter(c => c.sql === CASE_ACCESS_STATE_BATCH_SQL).map(c => c.params)).toEqual([[U, [C1]]]);
      expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
      expect(stateCalls(m.calls)).toBe(1); // the lower-case id is served from the same cache entry
    });

    it('one user\'s cached answer is never served to another user', async () => {
      const OTHER = '10000000-0000-4000-8000-000000000002';
      const m = make();
      await m.gate.check(user, [{ nCaseid: C1 }]);
      await m.gate.check({ userId: OTHER, isAdmin: false }, [{ nCaseid: C1 }]);
      expect(m.calls.map(c => c.params)).toEqual([[U, [C1]], [OTHER, [C1]]]);
    });

    it('child refs: one query per kind with the ids as one array, then one state query', async () => {
      const m = make({}, { [SESSION]: C1, [SESSION2]: C2, [FACT]: C1 });
      expect(await m.gate.check(user, [{ nSesid: [SESSION, SESSION2], nFSid: FACT }])).toEqual({ kind: 'pass' });
      expect(m.calls).toEqual([
        { sql: CASE_OF_REFS_SQL.session, params: [[SESSION, SESSION2]] },
        { sql: CASE_OF_REFS_SQL.fact, params: [[FACT]] },
        { sql: CASE_ACCESS_STATE_BATCH_SQL, params: [U, [C1, C2]] },
      ]);
    });

    it.each([
      ['fewer rows than ids', [{ nRefid: SESSION, nCaseid: C1 }]],
      ['a row for another id', [{ nRefid: SESSION2, nCaseid: C1 }, { nRefid: SESSION, nCaseid: C2 }]],
      ['a case that is not text', [{ nRefid: SESSION, nCaseid: 7 }, { nRefid: SESSION2, nCaseid: C2 }]],
    ])('a child batch with %s: its refs are unavailable and nothing is cached', async (_name, rows) => {
      const s = scripted(sql => (sql === CASE_OF_REFS_SQL.session ? rows : []));
      expect(await s.gate.check(user, [{ nSesid: [SESSION, SESSION2] }])).toEqual({ kind: 'unavailable' });
      expect(s.gate.size.child).toBe(0);
    });

    it('ref order still decides: an earlier ended case beats a later failed look-up, an earlier failed look-up beats a later ended case', async () => {
      const a = make({ [C1]: { bMember: true, bEnded: true } }, { [SESSION]: C1, [FACT]: null });
      expect(await a.gate.check(user, [{ nSesid: SESSION, nFSid: FACT }])).toEqual({ kind: 'ended', nCaseid: C1 });
      const b = make({ [C1]: { bMember: true, bEnded: true } }, { [DETAIL]: null, [SESSION]: C1 });
      expect(await b.gate.check(user, [{ nBundledetailid: DETAIL, nSesid: SESSION }])).toEqual({ kind: 'unavailable' });
      const c = make({ [C1]: { bMember: true, bEnded: true } }, { [SESSION]: null });
      expect(await c.gate.check(user, [{ nCaseid: C1, nSesid: SESSION }])).toEqual({ kind: 'ended', nCaseid: C1 });
    });
  });
});

describe('CaseAccessGate: an inactive team row is no membership (Task 30 R1, owner 2026-12-06 "Yes, block all")', () => {
  const REVOKED = { bMember: false, bEnded: false, bRevoked: true };

  it('a revoked person (rows in the case, none active, no assignment) is refused, with the limit on and off', async () => {
    const m = make({ [C1]: REVOKED });
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'revoked', nCaseid: C1 });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'revoked', nCaseid: C1 });
  });

  it('a revoked person is refused through a child id too (document, session ...)', async () => {
    const m = make({ [C1]: REVOKED }, { [SESSION]: C1 });
    expect(await m.gate.check(user, [{ nSesid: SESSION }], { limit: false })).toEqual({ kind: 'revoked', nCaseid: C1 });
  });

  it('with the limit off an ended member passes; a revoked one does not', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true }, [C2]: REVOKED });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'pass' });
    expect(await m.gate.check(user, [{ jCaseids: [C1, C2] }], { limit: false })).toEqual({ kind: 'revoked', nCaseid: C2 });
  });

  it('an active member, a never-member and an assignment-only person (bRevoked false) pass, as before', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: false }, [C2]: { bMember: false, bEnded: false } });
    expect(await m.gate.check(user, [{ jCaseids: [C1, C2] }])).toEqual({ kind: 'pass' });
    expect(await m.gate.check(user, [{ jCaseids: [C1, C2] }], { limit: false })).toEqual({ kind: 'pass' });
  });

  it('a platform admin passes with no query', async () => {
    const m = make({ [C1]: REVOKED });
    expect(await m.gate.check({ userId: U, isAdmin: true }, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'pass' });
    expect(m.calls).toHaveLength(0);
  });

  it('ref order decides between an ended and a revoked case (limit on)', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true }, [C2]: REVOKED });
    expect(await m.gate.check(user, [{ jCaseids: [C2, C1] }])).toEqual({ kind: 'revoked', nCaseid: C2 });
    expect(await m.gate.check(user, [{ jCaseids: [C1, C2] }])).toEqual({ kind: 'ended', nCaseid: C1 });
  });

  it('a revoked answer is kept only 5 000 ms: reactivated, the person is served again within 5 s', async () => {
    const m = make({ [C1]: REVOKED });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'revoked', nCaseid: C1 });
    m.state[C1] = { bMember: true, bEnded: false };
    m.advance(CASE_ACCESS_ENDED_TTL_MS - 1);
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'revoked', nCaseid: C1 });
    m.advance(1);
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'pass' });
  });

  it('forget drops a cached pass at once: made inactive, the next request is refused', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: false } });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'pass' });
    m.state[C1] = REVOKED;
    m.gate.forget(U, C1);
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'revoked', nCaseid: C1 });
  });
});

describe('CaseAccessGate.forgetCase (Task 30 R1: a role status change touches every holder in the case)', () => {
  it('drops every cached answer of that case, for every user, and keeps the other cases', async () => {
    const m = make();
    const other = '10000000-0000-4000-8000-000000000009';
    await m.gate.check(user, [{ jCaseids: [C1, C2] }]);
    await m.gate.check({ userId: other, isAdmin: false }, [{ nCaseid: C1 }]);
    expect(m.gate.size.state).toBe(3);
    m.gate.forgetCase(C1.toUpperCase());
    expect(m.gate.size.state).toBe(1);
    const before = stateCalls(m.calls);
    await m.gate.check(user, [{ nCaseid: C2 }]);
    expect(stateCalls(m.calls)).toBe(before);
  });
});

describe('CaseAccessGate with the switch off reads membership only (Task 30 fix round 1, I1)', () => {
  it('limit off: the membership-only text is asked, never the text that calls et_case_access_ended', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true } });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'pass' });
    expect(m.calls.map(c => c.sql)).toEqual([CASE_ACCESS_MEMBERSHIP_BATCH_SQL]);
  });

  it('limit on: the full text (membership and the limit) is asked, as before', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true } });
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
    expect(m.calls.map(c => c.sql)).toEqual([CASE_ACCESS_STATE_BATCH_SQL]);
  });

  it('limit off still refuses a revoked person, and a failed look-up is unavailable (fail closed), nothing cached', async () => {
    const r = make({ [C1]: { bMember: false, bEnded: false, bRevoked: true } });
    expect(await r.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'revoked', nCaseid: C1 });
    const f = make({ [C1]: null });
    expect(await f.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'unavailable' });
    expect(await f.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'unavailable' });
    expect(stateCalls(f.calls)).toBe(2);
  });

  it('an answer cached with the limit off is never served to a check with the limit on (and the other way round)', async () => {
    const m = make({ [C1]: { bMember: true, bEnded: true } });
    expect(await m.gate.check(user, [{ nCaseid: C1 }], { limit: false })).toEqual({ kind: 'pass' });
    expect(await m.gate.check(user, [{ nCaseid: C1 }])).toEqual({ kind: 'ended', nCaseid: C1 });
    expect(m.calls.map(c => c.sql)).toEqual([CASE_ACCESS_MEMBERSHIP_BATCH_SQL, CASE_ACCESS_STATE_BATCH_SQL]);
  });

  it('forget and forgetCase drop the answers of both modes', async () => {
    const m = make();
    await m.gate.check(user, [{ nCaseid: C1 }], { limit: false });
    await m.gate.check(user, [{ nCaseid: C1 }]);
    expect(m.gate.size.state).toBe(2);
    m.gate.forget(U, C1);
    expect(m.gate.size.state).toBe(0);
    await m.gate.check(user, [{ nCaseid: C1 }], { limit: false });
    await m.gate.check(user, [{ nCaseid: C1 }]);
    m.gate.forgetCase(C1);
    expect(m.gate.size.state).toBe(0);
  });
});
