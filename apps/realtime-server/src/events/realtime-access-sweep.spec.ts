import { SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL, SESSIONS_LIST_ACCESS_SQL } from '@app/permissions';
import { ACCESS_REVOKED_EVENT, ENDED_SESSIONS_SQL, RealtimeAccessSweep, SweepSocket } from './realtime-access-sweep';
import { RealtimeSessionAccess, RT_SESSIONS_CACHE_KEY, SESSION_ACCESS_SQL } from './realtime-socket-access';

/*
 * Task 24 (owner 2026-12-05: "Existing live connections continue receiving updates after access revocation - Critical"):
 * the periodic pass (and the CASE-ACCESS-CHANGED event) re-checks every session room a verified user socket holds
 * against the JOIN rule, not only the access limit. The rule answers which held sessions the person may STILL see; a
 * session missing from a successful answer is revoked (inactive / removed team row, assignment removed, access ended,
 * session deleted). Before Task 24 the pass asked ENDED_SESSIONS_SQL only and ran only while CASE_ACCESS_ENFORCE was on.
 */

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const SES_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const SES_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const CASE_A = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

type Sock = SweepSocket & { leave: jest.Mock; emit: jest.Mock; disconnect: jest.Mock };

function sock(opts: { id?: string; data?: any; rooms?: string[]; leave?: jest.Mock; user?: string } = {}): Sock {
  const id = opts.id ?? `sock-${Math.random().toString(36).slice(2, 10)}`;
  const user = opts.user ?? ME;
  const rooms = new Set<string>([id, `U${user}`, ...(opts.rooms ?? [])]);
  const data = 'data' in opts ? opts.data : { kind: 'user', userId: user, isAdmin: false };
  return {
    id, data, rooms,
    leave: opts.leave ?? jest.fn((r: string) => { rooms.delete(r); }),
    emit: jest.fn(),
    disconnect: jest.fn(),
  } as any;
}

const withCache = (user: string, ...ids: string[]) => ({
  kind: 'user', userId: user, isAdmin: false,
  [RT_SESSIONS_CACHE_KEY]: new Map(ids.map(i => [i.toLowerCase(), Date.now()])),
});

/**
 * A database: `allowed[user]` = sessions the user may still see; `ended[user]` = [session, case] pairs whose access
 * ended. Answers the two texts the pass asks, by their parameters.
 */
function db(world: { allowed?: Record<string, string[]>; ended?: Record<string, Array<[string, string]>> }) {
  return jest.fn(async (sql: string, params: any[]) => {
    const [ids, user] = params as [string[], string];
    const wanted = new Set(ids.map(i => i.toLowerCase()));
    if (sql === SESSIONS_LIST_ACCESS_SQL || sql === SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL) {
      return { success: true, data: (world.allowed?.[user] ?? []).filter(s => wanted.has(s.toLowerCase())).map(nSesid => ({ nSesid })) };
    }
    if (sql === ENDED_SESSIONS_SQL) {
      return { success: true, data: (world.ended?.[user] ?? []).filter(([s]) => wanted.has(s.toLowerCase())).map(([nSesid, nCaseid]) => ({ nSesid, nCaseid })) };
    }
    throw new Error(`unexpected sql ${sql}`);
  });
}

function expectOnce(mock: jest.Mock, ...args: unknown[]): void {
  expect(mock).toHaveBeenCalledTimes(1);
  expect(mock).toHaveBeenCalledWith(...args);
}

function make(rowQuery: jest.Mock, enforced = true) {
  const warn = jest.fn();
  return { sweep: new RealtimeAccessSweep({ rowQuery } as any, () => enforced, { warn }), warn };
}

describe('RealtimeAccessSweep (Task 24: re-check of joined session rooms against the join rule)', () => {
  it('event name', () => expect(ACCESS_REVOKED_EVENT).toBe('access-revoked'));

  it('member made inactive while joined: the room is left, the cached yes dropped, access-revoked to that socket only', async () => {
    const rowQuery = db({ allowed: { [ME]: [] } });
    const { sweep } = make(rowQuery);
    const s = sock({ rooms: [`S${SES_A}`], data: withCache(ME, SES_A) });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expect(rowQuery).toHaveBeenCalledWith(SESSIONS_LIST_ACCESS_SQL, [[SES_A], ME]);
    expectOnce(s.leave, `S${SES_A}`);
    expect(s.data[RT_SESSIONS_CACHE_KEY].has(SES_A)).toBe(false);
    expectOnce(s.emit, ACCESS_REVOKED_EVENT, { room: `S${SES_A}`, nSesid: SES_A, nCaseid: '', reason: 'revoked' });
    expect(s.rooms.has(`U${ME}`)).toBe(true);
    expect(s.disconnect).not.toHaveBeenCalled();
  });

  it('access limit passed while joined: evicted with reason ended and the case', async () => {
    const { sweep } = make(db({ allowed: { [ME]: [] }, ended: { [ME]: [[SES_A, CASE_A]] } }));
    const s = sock({ rooms: [`S${SES_A}`] });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expectOnce(s.emit, ACCESS_REVOKED_EVENT, { room: `S${SES_A}`, nSesid: SES_A, nCaseid: CASE_A, reason: 'ended' });
  });

  it('another member in the same room is unaffected; one query per socket', async () => {
    const rowQuery = db({ allowed: { [ME]: [], [OTHER]: [SES_A] } });
    const { sweep } = make(rowQuery);
    const mine = sock({ rooms: [`S${SES_A}`] });
    const theirs = sock({ rooms: [`S${SES_A}`], user: OTHER, data: withCache(OTHER, SES_A) });
    expect(await sweep.sweepOnce([mine, theirs])).toBe(1);
    expect(mine.leave).toHaveBeenCalledWith(`S${SES_A}`);
    expect(theirs.leave).not.toHaveBeenCalled();
    expect(theirs.emit).not.toHaveBeenCalled();
    expect(theirs.rooms.has(`S${SES_A}`)).toBe(true);
    expect(theirs.data[RT_SESSIONS_CACHE_KEY].has(SES_A)).toBe(true);
  });

  it('leaves only the revoked room of two', async () => {
    const { sweep } = make(db({ allowed: { [ME]: [SES_B] } }));
    const s = sock({ rooms: [`S${SES_A}`, `S${SES_B}`], data: withCache(ME, SES_A, SES_B) });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expectOnce(s.leave, `S${SES_A}`);
    expect(s.rooms.has(`S${SES_B}`)).toBe(true);
    expect(s.data[RT_SESSIONS_CACHE_KEY].has(SES_B)).toBe(true);
  });

  it('nothing revoked: no leave, no event, no ended query', async () => {
    const rowQuery = db({ allowed: { [ME]: [SES_A.toUpperCase()] } });
    const { sweep } = make(rowQuery);
    const s = sock({ rooms: [`S${SES_A}`] });
    expect(await sweep.sweepOnce([s])).toBe(0);
    expect(s.leave).not.toHaveBeenCalled();
    expect(rowQuery).toHaveBeenCalledTimes(1);
  });

  it('switch off: membership is still re-checked, with the limit-off text, and no ended query', async () => {
    const rowQuery = db({ allowed: { [ME]: [] }, ended: { [ME]: [[SES_A, CASE_A]] } });
    const { sweep } = make(rowQuery, false);
    const s = sock({ rooms: [`S${SES_A}`] });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expectOnce(rowQuery, SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL, [[SES_A], ME]);
    expect(s.emit).toHaveBeenCalledWith(ACCESS_REVOKED_EVENT, expect.objectContaining({ reason: 'revoked' }));
  });

  it('the enforcement switch is read on every pass', async () => {
    let on = false;
    const rowQuery = db({ allowed: { [ME]: [SES_A] } });
    const sweep = new RealtimeAccessSweep({ rowQuery } as any, () => on);
    const s = sock({ rooms: [`S${SES_A}`] });
    await sweep.sweepOnce([s]);
    on = true;
    await sweep.sweepOnce([s]);
    expect(rowQuery.mock.calls.map(c => c[0])).toEqual([SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL, SESSIONS_LIST_ACCESS_SQL]);
  });

  it('an ended query that fails after a confirmed revocation still evicts (reason revoked)', async () => {
    const rowQuery = jest.fn(async (sql: string) => sql === ENDED_SESSIONS_SQL ? Promise.reject(new Error('db blip')) : { success: true, data: [] });
    const { sweep } = make(rowQuery as any);
    const s = sock({ rooms: [`S${SES_A}`] });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expect(s.emit).toHaveBeenCalledWith(ACCESS_REVOKED_EVENT, { room: `S${SES_A}`, nSesid: SES_A, nCaseid: '', reason: 'revoked' });
  });

  it('never queries admin, service, anonymous, data-less or non-UUID sockets (device sockets live in /edge and never get here)', async () => {
    const rowQuery = db({});
    const { sweep } = make(rowQuery);
    const room = [`S${SES_A}`];
    const list = [
      sock({ rooms: room, data: { kind: 'user', userId: ME, isAdmin: true } }),
      sock({ rooms: room, data: { kind: 'service' } }),
      sock({ rooms: room, data: { kind: 'edge', nEdgeid: 'box-1' } }),
      sock({ rooms: room, data: { kind: 'anonymous' } }),
      sock({ rooms: room, data: undefined }),
      sock({ rooms: room, data: { kind: 'user', userId: '366' } }),
    ];
    expect(await sweep.sweepOnce(list)).toBe(0);
    expect(rowQuery).not.toHaveBeenCalled();
    list.forEach(s => expect(s.leave).not.toHaveBeenCalled());
  });

  it('does not query a socket that holds no session room', async () => {
    const rowQuery = db({});
    const { sweep } = make(rowQuery);
    expect(await sweep.sweepOnce([sock({ rooms: ['1', 'D5'] })])).toBe(0);
    expect(rowQuery).not.toHaveBeenCalled();
  });

  it('only the named users when the pass is for some users (CASE-ACCESS-CHANGED)', async () => {
    const rowQuery = db({ allowed: { [ME]: [], [OTHER]: [] } });
    const { sweep } = make(rowQuery);
    const mine = sock({ rooms: [`S${SES_A}`] });
    const theirs = sock({ rooms: [`S${SES_A}`], user: OTHER });
    expect(await sweep.sweepOnce([mine, theirs], [ME.toUpperCase()])).toBe(1);
    expect(mine.leave).toHaveBeenCalled();
    expect(theirs.leave).not.toHaveBeenCalled();
    expect(rowQuery.mock.calls.every(c => c[1][1] === ME)).toBe(true); // OTHER's socket was never asked about
  });

  it.each([
    ['throws', () => Promise.reject(new Error('db down'))],
    ['success false', () => Promise.resolve({ success: false, data: [] })],
    ['non-array data', () => Promise.resolve({ success: true, data: null })],
  ])('a lookup that %s keeps the socket in its room, warns once and goes on', async (_n, bad) => {
    const good = db({ allowed: { [OTHER]: [] } });
    const rowQuery = jest.fn().mockImplementationOnce(bad).mockImplementation(good);
    const { sweep, warn } = make(rowQuery);
    const s1 = sock({ rooms: [`S${SES_A}`] });
    const s2 = sock({ rooms: [`S${SES_B}`], user: OTHER });
    expect(await sweep.sweepOnce([s1, s2])).toBe(1);
    expect(s1.leave).not.toHaveBeenCalled();
    expect(s1.emit).not.toHaveBeenCalled();
    expect(s2.leave).toHaveBeenCalledWith(`S${SES_B}`);
    expect(warn).toHaveBeenCalledTimes(1);
    expect(warn.mock.calls[0][0]).toMatch(/\b1 socket/);
    expect(warn.mock.calls[0][0]).not.toContain(SES_A);
  });

  it('a row without a usable session id is not an answer for that session (it stays revoked only if absent)', async () => {
    const rowQuery = jest.fn(async (sql: string) => sql === ENDED_SESSIONS_SQL ? { success: true, data: [] } : { success: true, data: [{ nSesid: 7 }, { nSesid: SES_B }] });
    const { sweep } = make(rowQuery as any);
    const s = sock({ rooms: [`S${SES_A}`, `S${SES_B}`] });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expectOnce(s.leave, `S${SES_A}`);
  });

  it('keeps going when leave throws on one socket', async () => {
    const { sweep } = make(db({ allowed: {} }));
    const s1 = sock({ rooms: [`S${SES_A}`], leave: jest.fn(() => { throw new Error('gone'); }) });
    const s2 = sock({ rooms: [`S${SES_A}`] });
    await expect(sweep.sweepOnce([s1, s2])).resolves.toBe(1);
    expect(s1.emit).not.toHaveBeenCalled();
    expect(s2.leave).toHaveBeenCalledWith(`S${SES_A}`);
    expect(s2.emit).toHaveBeenCalledTimes(1);
  });

  it('several spellings of one session: every spelling left in one pass, one query, one event, cache dropped before the first leave', async () => {
    const MIXED = 'AaAaAaAa-aAaA-4AaA-8aAa-AaAaAaAaAaAa';
    const spellings = [`S${SES_A}`, `S${SES_A.toUpperCase()}`, `S${MIXED}`];
    const rowQuery = db({ allowed: { [ME]: [] } });
    const { sweep } = make(rowQuery);
    const s = sock({ rooms: spellings, data: withCache(ME, SES_A, SES_B) });
    const cachedAtLeave: boolean[] = [];
    s.leave.mockImplementation((r: string) => { cachedAtLeave.push(s.data[RT_SESSIONS_CACHE_KEY].has(SES_A)); s.rooms.delete(r); });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expect(rowQuery.mock.calls.filter(c => c[0] === SESSIONS_LIST_ACCESS_SQL)).toEqual([[SESSIONS_LIST_ACCESS_SQL, [[SES_A], ME]]]);
    expect(s.leave.mock.calls.map(c => c[0]).sort()).toEqual([...spellings].sort());
    expect(cachedAtLeave).toEqual([false, false, false]);
    expect(s.data[RT_SESSIONS_CACHE_KEY].has(SES_B)).toBe(true);
    expect(s.emit).toHaveBeenCalledTimes(1);
  });

  // Task 24 fix round 1 (M1): restored from the pre-Task-24 spec, rewritten for the join-rule pass.
  it('a leave that throws for one spelling does not stop the others', async () => {
    const MIXED = 'AaAaAaAa-aAaA-4AaA-8aAa-AaAaAaAaAaAa';
    const spellings = [`S${SES_A}`, `S${SES_A.toUpperCase()}`, `S${MIXED}`];
    const { sweep, warn } = make(db({ allowed: { [ME]: [] } }));
    const s = sock({ rooms: spellings, data: withCache(ME, SES_A) });
    s.leave.mockImplementation((r: string) => {
      if (r === spellings[1]) throw new Error('gone');
      s.rooms.delete(r);
    });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expect(s.leave).toHaveBeenCalledTimes(3);
    expect(s.rooms.has(spellings[0])).toBe(false);
    expect(s.rooms.has(spellings[2])).toBe(false);
    expect(s.rooms.has(spellings[1])).toBe(true); // still held: the next pass tries it again
    expect(s.data[RT_SESSIONS_CACHE_KEY].has(SES_A)).toBe(false);
    expect(s.emit).toHaveBeenCalledTimes(1);
    expect(warn).toHaveBeenCalledTimes(1);
  });

  it('a database that is down: ONE warn line for the pass, a socket whose two batches both fail counted once', async () => {
    const rowQuery = jest.fn().mockRejectedValue(new Error('db down'));
    const { sweep, warn } = make(rowQuery);
    const many = Array.from({ length: 201 }, (_, i) => `S00000000-0000-4000-8000-${String(i).padStart(12, '0')}`);
    const list = [
      sock({ rooms: many }), // two batches, both fail
      sock({ rooms: [`S${SES_A}`] }),
      sock({ rooms: [`S${SES_B}`], user: OTHER }),
    ];
    expect(await sweep.sweepOnce(list)).toBe(0);
    expect(rowQuery).toHaveBeenCalledTimes(4);
    expect(warn).toHaveBeenCalledTimes(1);
    expect(warn.mock.calls[0][0]).toMatch(/\b3 socket/);
    expect(warn.mock.calls[0][0]).not.toContain(SES_A);
    list.forEach(s => expect(s.leave).not.toHaveBeenCalled());
  });

  it('a throw, success false and odd data are counted together; a good socket still evicts; the next clean pass warns nothing', async () => {
    const good = db({ allowed: { [OTHER]: [] } });
    const rowQuery = jest.fn()
      .mockRejectedValueOnce(new Error('db down'))
      .mockResolvedValueOnce({ success: false })
      .mockResolvedValueOnce({ success: true, data: null })
      .mockImplementation(good);
    const { sweep, warn } = make(rowQuery);
    const bad = [sock({ rooms: [`S${SES_A}`] }), sock({ rooms: [`S${SES_A}`] }), sock({ rooms: [`S${SES_A}`] })];
    const ok = sock({ rooms: [`S${SES_B}`], user: OTHER });
    expect(await sweep.sweepOnce([...bad, ok])).toBe(1);
    expect(ok.leave).toHaveBeenCalledWith(`S${SES_B}`);
    bad.forEach(s => expect(s.leave).not.toHaveBeenCalled());
    expect(warn).toHaveBeenCalledTimes(1);
    expect(warn.mock.calls[0][0]).toMatch(/\b3 socket/);

    rowQuery.mockImplementation(db({ allowed: { [ME]: [SES_A] } }));
    expect(await sweep.sweepOnce(bad)).toBe(0);
    expect(warn).toHaveBeenCalledTimes(1);
  });

  it('asks in batches of 200 and evicts from the second batch', async () => {
    const ids = Array.from({ length: 201 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`);
    const last = ids[200];
    const rowQuery = db({ allowed: { [ME]: ids.slice(0, 200) } });
    const { sweep } = make(rowQuery);
    const s = sock({ rooms: ids.map(i => `S${i}`) });
    expect(await sweep.sweepOnce([s])).toBe(1);
    const allowedCalls = rowQuery.mock.calls.filter(c => c[0] === SESSIONS_LIST_ACCESS_SQL);
    expect(allowedCalls).toHaveLength(2);
    expect(allowedCalls[0][1][0]).toHaveLength(200);
    expect(allowedCalls[1][1][0]).toEqual([last]);
    expectOnce(s.leave, `S${last}`);
  });

  it('disconnects only a socket left with no room but its own id', async () => {
    const { sweep } = make(db({ allowed: {} }));
    const lone = sock({ rooms: [`S${SES_A}`] });
    lone.rooms.delete(`U${ME}`);
    const withUserRoom = sock({ rooms: [`S${SES_A}`] });
    await sweep.sweepOnce([lone, withUserRoom]);
    expect(lone.disconnect).toHaveBeenCalledWith(true);
    expect(withUserRoom.disconnect).not.toHaveBeenCalled();
  });

  it('a pass asked for while one runs is not lost: it runs right after, with the sockets it was given', async () => {
    let release!: (v: any) => void;
    const rowQuery = jest.fn()
      .mockReturnValueOnce(new Promise(r => { release = r; }))
      .mockResolvedValue({ success: true, data: [] });
    const { sweep } = make(rowQuery);
    const first = sock({ rooms: [`S${SES_A}`] });
    const second = sock({ rooms: [`S${SES_B}`], user: OTHER });
    const running = sweep.sweepOnce([first]);
    await Promise.resolve();
    const queued = sweep.sweepOnce([second], [OTHER]);
    expect(rowQuery).toHaveBeenCalledTimes(1);
    release({ success: true, data: [{ nSesid: SES_A }] });
    await running;
    await queued;
    await sweep.idle();
    expect(second.leave).toHaveBeenCalledWith(`S${SES_B}`);
  });

  it('after an eviction a re-join runs the normal join check (a reactivated person comes back)', async () => {
    const s = sock({ rooms: [`S${SES_A}`], data: withCache(ME, SES_A) });
    const { sweep } = make(db({ allowed: { [ME]: [] } }));
    await sweep.sweepOnce([s]);
    const joinQuery = jest.fn().mockResolvedValue({ success: true, data: [{ '?column?': 1 }] });
    const access = new RealtimeSessionAccess({ rowQuery: joinQuery } as any);
    await expect(access.canSeeSession(s, SES_A)).resolves.toBe(true);
    expectOnce(joinQuery, SESSION_ACCESS_SQL, [SES_A, ME]);
  });

  it('ENDED_SESSIONS_SQL binds ids as parameters', () => {
    expect(ENDED_SESSIONS_SQL).toContain('public.et_case_access_ended($2, r."nCaseid")');
    expect(ENDED_SESSIONS_SQL).toContain('ANY($1::uuid[])');
    expect(ENDED_SESSIONS_SQL).not.toContain('${');
  });
});
