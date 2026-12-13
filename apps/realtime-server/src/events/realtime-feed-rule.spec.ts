import { SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL, SESSIONS_LIST_ACCESS_SQL } from '@app/permissions';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { ACCESS_REVOKED_EVENT, RealtimeAccessSweep, SweepSocket } from './realtime-access-sweep';
import { FEED_SESSION_CASE_SQL, realtimeFeedRule } from './realtime-feed-rule';
import { RealtimeSessionAccess, SESSION_ACCESS_SQL } from './realtime-socket-access';

/*
 * Realtime card (front-end plan 2026-12-13-realtime-card, D1 + D3 (a)): a person whose Open the live feed is refused
 * (old code RT denied AND its switch on) may not join a session room nor read its feed over the socket, and a room
 * already joined is left on the next 60 s pass. A person with no active team row in the session's case (an assigned
 * person) keeps today's rule; a super admin is never asked; RT denied with its switch off keeps today's rule.
 */

const ME = '11111111-1111-4111-8111-111111111111';
const SES = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

interface World {
  canSee?: boolean;            // the session access rule (assignment / active team row / not ended)
  member?: boolean;            // an active TeamRelation row in the session's case
  denied?: string[];           // pm_get_user_permission jPermission
  enforced?: string[];         // pm_get_user_permission jEnforced (the switches)
  nCaseid?: string | null;     // the session's case (null = no row)
  fail?: RegExp;               // a SQL text that fails
  failPermission?: boolean;    // the old-code read fails
}

function fakeDb(w: World) {
  const calls: string[] = [];
  const rowQuery = jest.fn(async (sql: string, params: any[] = []) => {
    calls.push(sql);
    if (w.fail && w.fail.test(sql)) return { success: false, error: 'boom' };
    if (sql === SESSION_ACCESS_SQL) return { success: true, data: w.canSee === false ? [] : [{ '?column?': 1 }] };
    if (sql === SESSIONS_LIST_ACCESS_SQL || sql === SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL) {
      return { success: true, data: w.canSee === false ? [] : (params[0] as string[]).map((nSesid) => ({ nSesid })) };
    }
    if (sql === FEED_SESSION_CASE_SQL) return { success: true, data: w.nCaseid === null ? [] : [{ nCaseid: w.nCaseid ?? CASE }] };
    if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: w.member ?? true }] };
    throw new Error(`unexpected sql ${sql}`);
  });
  const executeRef = jest.fn(async () => (w.failPermission
    ? { success: false, error: 'boom' }
    : { success: true, data: [[{ jPermission: w.denied ?? [], jEnforced: w.enforced ?? w.denied ?? [] }]] }));
  return { db: { rowQuery, executeRef } as any, calls };
}

const userSocket = (extra: Record<string, unknown> = {}) => ({ data: { kind: 'user', userId: ME, isAdmin: false, ...extra } });

describe('realtimeFeedRule (Open the live feed, old code RT, switch rule)', () => {
  it('reads the session\'s case by parameter, then the RT switch rule for a member of that case', async () => {
    const { db } = fakeDb({});
    expect(await realtimeFeedRule(db)(SES, ME)).toEqual({ answer: 'yes', nCaseid: CASE });
    expect(db.rowQuery).toHaveBeenCalledWith(FEED_SESSION_CASE_SQL, [SES]);
    expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE, nMasterid: ME });
  });

  it('RT denied with its switch on: no', async () => {
    const { db } = fakeDb({ denied: ['RT'] });
    expect(await realtimeFeedRule(db)(SES, ME)).toEqual({ answer: 'no', nCaseid: CASE });
  });

  it('RT denied with its switch off: yes (today\'s rule)', async () => {
    const { db } = fakeDb({ denied: ['RT'], enforced: [] });
    expect((await realtimeFeedRule(db)(SES, ME)).answer).toBe('yes');
  });

  it('another old code denied does not refuse the feed', async () => {
    const { db } = fakeDb({ denied: ['CP', 'TS'] });
    expect((await realtimeFeedRule(db)(SES, ME)).answer).toBe('yes');
  });

  it('a person with no active team row (assigned only) keeps today\'s rule', async () => {
    const { db } = fakeDb({ member: false, denied: ['RT'] });
    expect((await realtimeFeedRule(db)(SES, ME)).answer).toBe('yes');
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a session with no row adds no refusal (the access rule decides)', async () => {
    const { db } = fakeDb({ nCaseid: null, denied: ['RT'] });
    expect(await realtimeFeedRule(db)(SES, ME)).toEqual({ answer: 'yes', nCaseid: null });
  });

  it('a read that fails is unknown (case, membership or the old-code row)', async () => {
    expect((await realtimeFeedRule(fakeDb({ fail: /RSessionMaster/ }).db)(SES, ME)).answer).toBe('unknown');
    expect((await realtimeFeedRule(fakeDb({ fail: /TeamRelation/ }).db)(SES, ME)).answer).toBe('unknown');
    expect((await realtimeFeedRule(fakeDb({ failPermission: true }).db)(SES, ME)).answer).toBe('unknown');
  });

  it('a bad id is unknown and asks nothing', async () => {
    const { db, calls } = fakeDb({});
    expect((await realtimeFeedRule(db)('not-a-uuid', ME)).answer).toBe('unknown');
    expect((await realtimeFeedRule(db)(SES, 'nobody')).answer).toBe('unknown');
    expect(calls).toHaveLength(0);
  });
});

describe('RealtimeSessionAccess with the feed rule (join-room, fetch-data, fetch-missing-page)', () => {
  it('RT refused: the room is not joined and the feed not served', async () => {
    const { db } = fakeDb({ denied: ['RT'] });
    expect(await new RealtimeSessionAccess(db, Date.now, realtimeFeedRule(db)).canSeeSession(userSocket(), SES)).toBe(false);
  });

  it('RT allowed or its switch off: joins as today', async () => {
    const on = fakeDb({});
    expect(await new RealtimeSessionAccess(on.db, Date.now, realtimeFeedRule(on.db)).canSeeSession(userSocket(), SES)).toBe(true);
    const off = fakeDb({ denied: ['RT'], enforced: [] });
    expect(await new RealtimeSessionAccess(off.db, Date.now, realtimeFeedRule(off.db)).canSeeSession(userSocket(), SES)).toBe(true);
  });

  it('a feed rule that cannot be read refuses (fails closed, as the access rule does)', async () => {
    const { db } = fakeDb({ failPermission: true });
    expect(await new RealtimeSessionAccess(db, Date.now, realtimeFeedRule(db)).canSeeSession(userSocket(), SES)).toBe(false);
  });

  it('the access rule says no: the feed rule is not asked', async () => {
    const { db } = fakeDb({ canSee: false });
    expect(await new RealtimeSessionAccess(db, Date.now, realtimeFeedRule(db)).canSeeSession(userSocket(), SES)).toBe(false);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a super admin joins without any query', async () => {
    const { db, calls } = fakeDb({ denied: ['RT'] });
    expect(await new RealtimeSessionAccess(db, Date.now, realtimeFeedRule(db)).canSeeSession(userSocket({ isAdmin: true }), SES)).toBe(true);
    expect(calls).toHaveLength(0);
  });

  it('without a feed rule (the HTTP session gate) nothing changes: no case or permission read', async () => {
    const { db, calls } = fakeDb({ denied: ['RT'] });
    expect(await new RealtimeSessionAccess(db).canSeeSession(userSocket(), SES)).toBe(true);
    expect(calls).toEqual([SESSION_ACCESS_SQL]);
    expect(db.executeRef).not.toHaveBeenCalled();
  });
});

describe('RealtimeAccessSweep with the feed rule (the 60 s pass)', () => {
  function sock(rooms: string[], data: any = { kind: 'user', userId: ME, isAdmin: false }) {
    const set = new Set<string>(['sock-1', `U${ME}`, ...rooms]);
    return { id: 'sock-1', data, rooms: set, leave: jest.fn((r: string) => { set.delete(r); }), emit: jest.fn(), disconnect: jest.fn() } as unknown as SweepSocket & { leave: jest.Mock; emit: jest.Mock; disconnect: jest.Mock };
  }

  it('RT refused while in the room: the room is left with reason permission and the case', async () => {
    const { db } = fakeDb({ denied: ['RT'] });
    const s = sock([`S${SES}`]);
    const left = await new RealtimeAccessSweep(db, () => true, undefined, realtimeFeedRule(db)).sweepOnce([s]);
    expect(left).toBe(1);
    expect(s.leave).toHaveBeenCalledWith(`S${SES}`);
    expect(s.emit).toHaveBeenCalledWith(ACCESS_REVOKED_EVENT, { room: `S${SES}`, nSesid: SES, nCaseid: CASE, reason: 'permission' });
  });

  it('RT allowed, or its switch off: the room stays', async () => {
    for (const w of [{}, { denied: ['RT'], enforced: [] }]) {
      const { db } = fakeDb(w);
      const s = sock([`S${SES}`]);
      expect(await new RealtimeAccessSweep(db, () => true, undefined, realtimeFeedRule(db)).sweepOnce([s])).toBe(0);
      expect(s.leave).not.toHaveBeenCalled();
    }
  });

  it('a feed rule that cannot be read leaves the room as it is (the next pass asks again)', async () => {
    const { db } = fakeDb({ failPermission: true });
    const s = sock([`S${SES}`]);
    expect(await new RealtimeAccessSweep(db, () => true, undefined, realtimeFeedRule(db)).sweepOnce([s])).toBe(0);
    expect(s.leave).not.toHaveBeenCalled();
  });

  it('a super admin socket is never asked', async () => {
    const { db, calls } = fakeDb({ denied: ['RT'] });
    const s = sock([`S${SES}`], { kind: 'user', userId: ME, isAdmin: true });
    expect(await new RealtimeAccessSweep(db, () => true, undefined, realtimeFeedRule(db)).sweepOnce([s])).toBe(0);
    expect(calls).toHaveLength(0);
  });

  it('without a feed rule the pass is unchanged (no case or permission read)', async () => {
    const { db } = fakeDb({ denied: ['RT'] });
    const s = sock([`S${SES}`]);
    expect(await new RealtimeAccessSweep(db, () => true).sweepOnce([s])).toBe(0);
    expect(db.executeRef).not.toHaveBeenCalled();
  });
});
