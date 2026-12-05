import { ENDED_SESSIONS_SQL, RealtimeAccessSweep, SESSION_ACCESS_ENDED_EVENT, SweepSocket } from './realtime-access-sweep';
import { RT_SESSIONS_CACHE_KEY } from './realtime-socket-access';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const SES_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const SES_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const CASE_A = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

function sock(opts: { id?: string; data?: any; rooms?: string[]; leave?: jest.Mock; emit?: jest.Mock } = {}): SweepSocket & { leave: jest.Mock; emit: jest.Mock } {
  const id = opts.id ?? `sock-${Math.random().toString(36).slice(2, 10)}`;
  const rooms = new Set<string>([id, ...(opts.rooms ?? [])]);
  const data = 'data' in opts ? opts.data : { kind: 'user', userId: ME, isAdmin: false };
  return {
    id,
    data,
    rooms,
    leave: opts.leave ?? jest.fn((r: string) => { rooms.delete(r); }),
    emit: opts.emit ?? jest.fn(),
  } as any;
}

const withCache = (...ids: string[]) => ({
  kind: 'user', userId: ME, isAdmin: false,
  [RT_SESSIONS_CACHE_KEY]: new Map(ids.map(i => [i.toLowerCase(), Date.now()])),
});

function make(rowQuery: jest.Mock, enforced = true) {
  const warn = jest.fn();
  return { sweep: new RealtimeAccessSweep({ rowQuery } as any, () => enforced, { warn }), warn };
}
const ended = (...rows: Array<[string, string]>) => jest.fn().mockResolvedValue({ success: true, data: rows.map(([nSesid, nCaseid]) => ({ nSesid, nCaseid })) });

describe('RealtimeAccessSweep', () => {
  it('does nothing when enforcement is off', async () => {
    const rowQuery = ended([SES_A, CASE_A]);
    const { sweep } = make(rowQuery, false);
    const s = sock({ rooms: [`S${SES_A}`] });
    expect(await sweep.sweepOnce([s])).toBe(0);
    expect(rowQuery).not.toHaveBeenCalled();
    expect(s.leave).not.toHaveBeenCalled();
  });

  it('removes an ended session room, its cache entry, and tells that socket only', async () => {
    const rowQuery = ended([SES_A, CASE_A]);
    const { sweep } = make(rowQuery);
    const s = sock({ rooms: [`S${SES_A}`], data: withCache(SES_A) });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expect(rowQuery).toHaveBeenCalledWith(ENDED_SESSIONS_SQL, [[SES_A], ME]);
    expect(s.leave).toHaveBeenCalledTimes(1);
    expect(s.leave).toHaveBeenCalledWith(`S${SES_A}`);
    expect(s.data[RT_SESSIONS_CACHE_KEY].has(SES_A)).toBe(false);
    expect(s.emit).toHaveBeenCalledTimes(1);
    expect(s.emit).toHaveBeenCalledWith(SESSION_ACCESS_ENDED_EVENT, { nSesid: SES_A, nCaseid: CASE_A });
    expect(SESSION_ACCESS_ENDED_EVENT).toBe('session-access-ended');
  });

  it('leaves only the ended room of two', async () => {
    const { sweep } = make(ended([SES_A, CASE_A]));
    const s = sock({ rooms: [`S${SES_A}`, `S${SES_B}`], data: withCache(SES_A, SES_B) });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expect(s.leave).toHaveBeenCalledTimes(1);
    expect(s.rooms.has(`S${SES_B}`)).toBe(true);
    expect(s.data[RT_SESSIONS_CACHE_KEY].has(SES_B)).toBe(true);
  });

  it('matches ids case-insensitively and leaves with the held spelling', async () => {
    const upper = SES_A.toUpperCase();
    const s1 = sock({ rooms: [`S${upper}`], data: withCache(SES_A) });
    const { sweep } = make(ended([SES_A, CASE_A.toUpperCase()]));
    expect(await sweep.sweepOnce([s1])).toBe(1);
    expect(s1.leave).toHaveBeenCalledWith(`S${upper}`);
    expect(s1.emit).toHaveBeenCalledWith(SESSION_ACCESS_ENDED_EVENT, { nSesid: SES_A, nCaseid: CASE_A });
    expect(s1.data[RT_SESSIONS_CACHE_KEY].size).toBe(0);

    const s2 = sock({ rooms: [`S${SES_A}`] });
    const { sweep: sweep2 } = make(ended([upper, CASE_A]));
    expect(await sweep2.sweepOnce([s2])).toBe(1);
    expect(s2.leave).toHaveBeenCalledWith(`S${SES_A}`);
  });

  it('ignores a row for a session the socket does not hold', async () => {
    const { sweep } = make(ended([SES_B, CASE_A]));
    const s = sock({ rooms: [`S${SES_A}`] });
    expect(await sweep.sweepOnce([s])).toBe(0);
    expect(s.leave).not.toHaveBeenCalled();
    expect(s.emit).not.toHaveBeenCalled();
  });

  it('never queries admin, service, anonymous, data-less or non-UUID sockets', async () => {
    const rowQuery = ended([SES_A, CASE_A]);
    const { sweep } = make(rowQuery);
    const room = [`S${SES_A}`];
    const list = [
      sock({ rooms: room, data: { kind: 'user', userId: ME, isAdmin: true } }),
      sock({ rooms: room, data: { kind: 'service' } }),
      sock({ rooms: room, data: { kind: 'anonymous' } }),
      sock({ rooms: room, data: undefined }),
      sock({ rooms: room, data: { kind: 'user', userId: '366' } }),
    ];
    expect(await sweep.sweepOnce(list)).toBe(0);
    expect(rowQuery).not.toHaveBeenCalled();
    list.forEach(s => expect(s.leave).not.toHaveBeenCalled());
  });

  it('does not query a socket that holds no session room', async () => {
    const rowQuery = ended([SES_A, CASE_A]);
    const { sweep } = make(rowQuery);
    const s = sock({ rooms: [`U${ME}`, '1', 'D5'] });
    expect(await sweep.sweepOnce([s])).toBe(0);
    expect(rowQuery).not.toHaveBeenCalled();
  });

  it.each([
    ['throws', () => jest.fn().mockRejectedValue(new Error('db down'))],
    ['success false', () => jest.fn().mockResolvedValue({ success: false, data: [{ nSesid: SES_A, nCaseid: CASE_A }] })],
    ['non-array data', () => jest.fn().mockResolvedValue({ success: true, data: null })],
  ])('a query that %s evicts nothing, warns once and goes on', async (_n, mk) => {
    const bad = mk();
    const good = jest.fn().mockResolvedValue({ success: true, data: [{ nSesid: SES_B, nCaseid: CASE_A }] });
    const rowQuery = jest.fn().mockImplementationOnce(bad).mockImplementationOnce(good);
    const { sweep, warn } = make(rowQuery);
    const s1 = sock({ rooms: [`S${SES_A}`] });
    const s2 = sock({ rooms: [`S${SES_B}`], data: { kind: 'user', userId: OTHER, isAdmin: false } });
    expect(await sweep.sweepOnce([s1, s2])).toBe(1);
    expect(s1.leave).not.toHaveBeenCalled();
    expect(s1.emit).not.toHaveBeenCalled();
    expect(warn).toHaveBeenCalledTimes(1);
    expect(warn.mock.calls[0][0]).not.toContain(SES_A);
    expect(s2.leave).toHaveBeenCalledWith(`S${SES_B}`);
  });

  it('keeps going when leave throws on one socket', async () => {
    const rowQuery = jest.fn()
      .mockResolvedValueOnce({ success: true, data: [{ nSesid: SES_A, nCaseid: CASE_A }] })
      .mockResolvedValueOnce({ success: true, data: [{ nSesid: SES_A, nCaseid: CASE_A }] });
    const { sweep } = make(rowQuery);
    const s1 = sock({ rooms: [`S${SES_A}`], leave: jest.fn(() => { throw new Error('gone'); }) });
    const s2 = sock({ rooms: [`S${SES_A}`] });
    await expect(sweep.sweepOnce([s1, s2])).resolves.toBe(1);
    expect(s2.leave).toHaveBeenCalledWith(`S${SES_A}`);
    expect(s2.emit).toHaveBeenCalledTimes(1);
  });

  describe('several spellings of one session room (security review S2)', () => {
    const MIXED = 'AaAaAaAa-aAaA-4AaA-8aAa-AaAaAaAaAaAa';
    const spellings = [`S${SES_A}`, `S${SES_A.toUpperCase()}`, `S${MIXED}`];

    it('leaves every held spelling in one pass, asks once, emits once, and drops the cache entry before the first leave', async () => {
      const rowQuery = ended([SES_A, CASE_A]);
      const { sweep } = make(rowQuery);
      const cachedAtLeave: boolean[] = [];
      const s = sock({ rooms: spellings, data: withCache(SES_A, SES_B) });
      s.leave.mockImplementation((r: string) => {
        cachedAtLeave.push(s.data[RT_SESSIONS_CACHE_KEY].has(SES_A));
        s.rooms.delete(r);
      });

      expect(await sweep.sweepOnce([s])).toBe(1);
      expect(rowQuery).toHaveBeenCalledTimes(1);
      expect(rowQuery).toHaveBeenCalledWith(ENDED_SESSIONS_SQL, [[SES_A], ME]);
      expect(s.leave.mock.calls.map(c => c[0]).sort()).toEqual([...spellings].sort());
      for (const r of spellings) expect(s.rooms.has(r)).toBe(false);
      expect(cachedAtLeave).toEqual([false, false, false]);
      expect(s.data[RT_SESSIONS_CACHE_KEY].has(SES_A)).toBe(false);
      expect(s.data[RT_SESSIONS_CACHE_KEY].has(SES_B)).toBe(true);
      expect(s.emit).toHaveBeenCalledTimes(1);
      expect(s.emit).toHaveBeenCalledWith(SESSION_ACCESS_ENDED_EVENT, { nSesid: SES_A, nCaseid: CASE_A });
    });

    it('a leave that throws for one spelling does not stop the others', async () => {
      const { sweep, warn } = make(ended([SES_A, CASE_A]));
      const s = sock({ rooms: spellings, data: withCache(SES_A) });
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
  });

  it('a second pass while one is running returns 0 without querying', async () => {
    let release!: (v: any) => void;
    const rowQuery = jest.fn().mockReturnValue(new Promise(r => { release = r; }));
    const { sweep } = make(rowQuery);
    const s = sock({ rooms: [`S${SES_A}`] });
    const first = sweep.sweepOnce([s]);
    await Promise.resolve();
    expect(await sweep.sweepOnce([s])).toBe(0);
    expect(rowQuery).toHaveBeenCalledTimes(1);
    release({ success: true, data: [] });
    expect(await first).toBe(0);
    // and a later pass runs again
    rowQuery.mockResolvedValueOnce({ success: true, data: [] });
    await sweep.sweepOnce([s]);
    expect(rowQuery).toHaveBeenCalledTimes(2);
  });

  it('queries in batches of 200 and evicts from the second batch', async () => {
    const ids = Array.from({ length: 201 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`);
    const last = ids[200];
    const rowQuery = jest.fn()
      .mockResolvedValueOnce({ success: true, data: [] })
      .mockResolvedValueOnce({ success: true, data: [{ nSesid: last, nCaseid: CASE_A }] });
    const { sweep } = make(rowQuery);
    const s = sock({ rooms: ids.map(i => `S${i}`) });
    expect(await sweep.sweepOnce([s])).toBe(1);
    expect(rowQuery).toHaveBeenCalledTimes(2);
    expect(rowQuery.mock.calls[0][1][0]).toHaveLength(200);
    expect(rowQuery.mock.calls[1][1][0]).toEqual([last]);
    expect(s.leave).toHaveBeenCalledWith(`S${last}`);
  });

  describe('robustness (task 14 H3)', () => {
    it.each([
      ['no nCaseid', { nSesid: SES_A }],
      ['a null nCaseid', { nSesid: SES_A, nCaseid: null }],
      ['a numeric nCaseid', { nSesid: SES_A, nCaseid: 7 }],
      ['an empty nCaseid', { nSesid: SES_A, nCaseid: '' }],
    ])('a row with %s is skipped: no leave, no event', async (_n, row) => {
      const { sweep } = make(jest.fn().mockResolvedValue({ success: true, data: [row] }));
      const s = sock({ rooms: [`S${SES_A}`], data: withCache(SES_A) });
      expect(await sweep.sweepOnce([s])).toBe(0);
      expect(s.leave).not.toHaveBeenCalled();
      expect(s.emit).not.toHaveBeenCalled();
      expect(s.rooms.has(`S${SES_A}`)).toBe(true);
    });

    it('a skipped row does not stop a good row for another session', async () => {
      const { sweep } = make(jest.fn().mockResolvedValue({ success: true, data: [{ nSesid: SES_A }, { nSesid: SES_B, nCaseid: CASE_A }] }));
      const s = sock({ rooms: [`S${SES_A}`, `S${SES_B}`] });
      expect(await sweep.sweepOnce([s])).toBe(1);
      expect(s.leave.mock.calls).toEqual([[`S${SES_B}`]]);
      expect(s.emit.mock.calls).toEqual([[SESSION_ACCESS_ENDED_EVENT, { nSesid: SES_B, nCaseid: CASE_A }]]);
    });

    it('a database that is down: ONE warn line for the pass, with the count of sockets that failed', async () => {
      const rowQuery = jest.fn().mockRejectedValue(new Error('db down'));
      const { sweep, warn } = make(rowQuery);
      const many = Array.from({ length: 201 }, (_, i) => `S00000000-0000-4000-8000-${String(i).padStart(12, '0')}`);
      const list = [
        sock({ rooms: many }), // two batches, both fail
        sock({ rooms: [`S${SES_A}`] }),
        sock({ rooms: [`S${SES_B}`], data: { kind: 'user', userId: OTHER, isAdmin: false } }),
      ];
      expect(await sweep.sweepOnce(list)).toBe(0);
      expect(rowQuery).toHaveBeenCalledTimes(4);
      expect(warn).toHaveBeenCalledTimes(1);
      expect(warn.mock.calls[0][0]).toMatch(/\b3 socket/);
      expect(warn.mock.calls[0][0]).not.toContain(SES_A);
      list.forEach(s => expect(s.leave).not.toHaveBeenCalled());
    });

    it('a throw, success false and odd data are counted together; a good socket still evicts; the next clean pass warns nothing', async () => {
      const rowQuery = jest.fn()
        .mockRejectedValueOnce(new Error('db down'))
        .mockResolvedValueOnce({ success: false })
        .mockResolvedValueOnce({ success: true, data: null })
        .mockResolvedValueOnce({ success: true, data: [{ nSesid: SES_B, nCaseid: CASE_A }] });
      const { sweep, warn } = make(rowQuery);
      const bad = [sock({ rooms: [`S${SES_A}`] }), sock({ rooms: [`S${SES_A}`] }), sock({ rooms: [`S${SES_A}`] })];
      const good = sock({ rooms: [`S${SES_B}`] });
      expect(await sweep.sweepOnce([...bad, good])).toBe(1);
      expect(good.leave).toHaveBeenCalledWith(`S${SES_B}`);
      expect(warn).toHaveBeenCalledTimes(1);
      expect(warn.mock.calls[0][0]).toMatch(/\b3 socket/);

      rowQuery.mockResolvedValue({ success: true, data: [] });
      expect(await sweep.sweepOnce([...bad, good])).toBe(0);
      expect(warn).toHaveBeenCalledTimes(1);
    });
  });

  it('SQL binds ids as parameters', () => {
    expect(ENDED_SESSIONS_SQL).toContain('public.et_case_access_ended($2, r."nCaseid")');
    expect(ENDED_SESSIONS_SQL).toContain('ANY($1::uuid[])');
    expect(ENDED_SESSIONS_SQL).not.toContain('${');
  });
});
