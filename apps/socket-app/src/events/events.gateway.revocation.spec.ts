import { CASE_OBJECTS_ACCESS_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { CASE_ACCESS_CHANGED_TOPIC } from '@app/global/case-access';
import { EventsGateway } from './events.gateway';
import { UsersService } from '../services/users/users.service';
import { ACCESS_REVOKED_EVENT, FACT_VIEW_SQL, PRESENT_ROLE_SQL, PRESENT_STANDING_SQL, SocketRoomAccess } from './socket-room-access';
import { SocketController } from '../controllers/socket.controller';
import { RealtimeService } from '../services/realtime/realtime.service';

/*
 * Task 24 (socket-app), as ruled in fix round 1 (I2): a person whose access ends while their socket sits in a
 * Presentation room (P<nPresentid>) or a FACT comment room (FACT_<nFSid>) is taken out of the room; the host, the other
 * members, the platform admin and service sockets keep receiving; the person comes back through the normal join check.
 * The join rule and the re-check rule are the same function in each room:
 *  - Presentation: the existing host / member rule (PRESENT_ROLE_SQL) AND an active account (UserMaster, the sign-in
 *    test) AND NOT (a team row in the presentation's case that is inactive, or ended while the switch is on). People
 *    with no team row (external hosts / members) are governed by the presentation rule alone. Admin: exempt from the
 *    team-row part only.
 *  - FACT: the view rule (FACT_VIEW_SQL) AND the Task 20 B2 read rule (platform admin, active member, or the owner
 *    assigned to a session of the case; the access limit while the switch is on).
 * The database is a small in-memory world answering those texts by who is allowed.
 */

const HOST = '11111111-1111-4111-8111-111111111111';
const A = '22222222-2222-4222-8222-222222222222'; // member, made inactive
const B = '33333333-3333-4333-8333-333333333333'; // member
const ADMIN = '44444444-4444-4444-8444-444444444444'; // platform admin, a presentation member with no team row
const EXT = '77777777-7777-4777-8777-777777777777'; // external presentation member: no team row in the case
const PRES = '55555555-5555-4555-8555-555555555555';
const FACT = '66666666-6666-4666-8666-666666666666';
const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const PROOM = `P${PRES}`;
const FROOM = `FACT_${FACT}`;

function world() {
  const team = new Map<string, 'A' | 'I'>([[HOST, 'A'], [A, 'A'], [B, 'A']]);
  const ended = new Set<string>();
  const accountOff = new Set<string>();
  const admins = new Set<string>([ADMIN]);
  const members = new Set<string>([A, B, ADMIN, EXT]);
  const viewers = new Set<string>([HOST, A, B, ADMIN]);
  const owner = { id: HOST };
  const assigned = new Set<string>();
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === PRESENT_ROLE_SQL) {
      return { success: true, data: params[0] === PRES ? [{ isHost: params[1] === HOST, isMember: members.has(params[1]) }] : [] };
    }
    if (sql === PRESENT_STANDING_SQL) {
      const u = params[1];
      return {
        success: true, data: params[0] === PRES ? [{
          nCaseid: CASE, bAccountActive: !accountOff.has(u) || admins.has(u), bAdmin: admins.has(u),
          bHasRow: team.has(u), bActiveRow: team.get(u) === 'A', bEnded: team.has(u) && ended.has(u),
        }] : [],
      };
    }
    if (sql === FACT_VIEW_SQL) return { success: true, data: params[0] === FACT && viewers.has(params[1]) ? [{ '?column?': 1 }] : [] };
    if (sql === CASE_OBJECTS_ACCESS_SQL.fact) {
      const [u, ids] = params as [string, string[]];
      return { success: true, data: [{ nRefid: ids[0], nCaseid: ids[0] === FACT ? CASE : null, bAdmin: admins.has(u), bMember: team.get(u) === 'A', bEnded: team.has(u) && ended.has(u) }] };
    }
    if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
      const [u, id] = params as [string, string];
      return { success: true, data: id === FACT ? [{ nCaseid: CASE, bOwnerAssigned: u === owner.id && assigned.has(u) }] : [] };
    }
    throw new Error(`unexpected sql ${sql}`);
  });

  const sockets = new Map<string, any>();
  const server: any = {
    sockets: {
      sockets,
      adapter: {
        get rooms() {
          const map = new Map<string, Set<string>>();
          for (const s of sockets.values()) for (const r of s.rooms) (map.get(r) ?? map.set(r, new Set()).get(r)!).add(s.id);
          return map;
        },
      },
    },
    // one emit to several rooms reaches each socket once, as socket.io does
    to: (target: string | string[]) => ({
      emit: (event: string, payload: any) => {
        const rooms = Array.isArray(target) ? target : [target];
        for (const s of sockets.values()) if (rooms.some((r) => s.rooms.has(r))) s.inbox.push({ event, payload });
      },
    }),
    in: (room: string) => ({ fetchSockets: async () => [...sockets.values()].filter(s => s.rooms.has(room)) }),
  };
  const make = (id: string, data: any) => {
    const rooms = new Set<string>([id]);
    const s: any = {
      id, data, rooms, inbox: [] as Array<{ event: string; payload: any }>,
      handshake: { query: {}, auth: {}, headers: {} },
      join: jest.fn((r: string) => { rooms.add(r); }),
      leave: jest.fn((r: string) => { rooms.delete(r); }),
      emit: jest.fn((event: string, payload: any) => s.inbox.push({ event, payload })),
      disconnect: jest.fn(),
    };
    sockets.set(id, s);
    return s;
  };
  const redis = { addUser: jest.fn().mockResolvedValue(undefined), removeUser: jest.fn().mockResolvedValue(undefined) };
  const users = new UsersService();
  const log = { info: jest.fn(), error: jest.fn() };
  const stub = () => ({ setServer: jest.fn() });
  const db = { rowQuery, executeRef: jest.fn().mockResolvedValue({ success: true }) };
  const gateway = new EventsGateway(
    log as any, users, stub() as any, stub() as any, stub() as any, stub() as any, stub() as any,
    db as any, redis as any, stub() as any, stub() as any, stub() as any,
  );
  gateway.server = server;
  for (const level of ['log', 'warn', 'error'] as const) jest.spyOn((gateway as any).logger, level).mockImplementation(() => undefined);
  return { gateway, server, sockets, make, team, ended, accountOff, admins, members, viewers, owner, assigned, rowQuery, redis, users };
}

const said = (s: any, event: string) => s.inbox.filter((m: any) => m.event === event).map((m: any) => m.payload);
const revoked = (s: any) => said(s, ACCESS_REVOKED_EVENT);

async function slide(server: any, n: number) {
  server.to(PROOM).emit('presentation', { event: 'POSITION', data: { n } });
  server.to(FROOM).emit('factsheet-comments', { n });
}
const slides = (s: any) => said(s, 'presentation').filter((p: any) => p.event === 'POSITION').map((p: any) => p.data.n);
const comments = (s: any) => said(s, 'factsheet-comments').map((p: any) => p.n);

async function withSwitch<T>(on: boolean, fn: () => Promise<T>): Promise<T> {
  const prev = process.env.CASE_ACCESS_ENFORCE;
  process.env.CASE_ACCESS_ENFORCE = on ? 'true' : 'false';
  try { return await fn(); } finally {
    if (prev === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = prev;
  }
}

beforeAll(() => {
  jest.spyOn(console, 'log').mockImplementation(() => { });
  jest.spyOn(console, 'error').mockImplementation(() => { });
});
afterAll(() => jest.restoreAllMocks());

describe('socket-app join rules as ruled (Task 24 fix round 1, I2)', () => {
  it('PRESENT_STANDING_SQL is read only, one presentation, the sign-in account test, team rows of the presentation\'s case, the existing ended function', () => {
    const sql = PRESENT_STANDING_SQL;
    expect(sql.trimStart().startsWith('SELECT')).toBe(true);
    expect(sql).not.toMatch(/\b(INSERT|UPDATE|DELETE|DROP|ALTER|TRUNCATE)\b/i);
    expect(sql).toContain(`FROM present."PresentationMaster" p WHERE p."nPresentid" = $1::uuid LIMIT 1`);
    expect(sql).toContain(`(u."cStatus" = 'A' OR u."isAdmin" = true)`); // et_user_login's account test
    expect(sql).toContain(`t."nCaseid" = p."nCaseid" AND t."nUserid" = $2::uuid AND t."cStatus" = 'A'`);
    expect(sql).toContain(`public.et_case_access_ended($2::uuid, p."nCaseid")`);
  });

  it('external presentation member and a host with no team row join (no new "must be on the team" rule)', async () => {
    const w = world();
    w.team.delete(HOST);
    const access = new SocketRoomAccess({ rowQuery: w.rowQuery });
    await expect(access.presentRole(w.make('e', { kind: 'user', userId: EXT, isAdmin: false }), PRES)).resolves.toBe('member');
    await expect(access.presentRole(w.make('h', { kind: 'user', userId: HOST, isAdmin: false }), PRES)).resolves.toBe('host');
  });

  it('presentation join refused for: inactive team row, account not active, ended row with the switch on; allowed for ended with it off', async () => {
    const w = world();
    const access = new SocketRoomAccess({ rowQuery: w.rowQuery });
    w.team.set(A, 'I');
    await expect(access.presentRole(w.make('a', { kind: 'user', userId: A }), PRES)).resolves.toBeNull();
    w.accountOff.add(EXT);
    await expect(access.presentRole(w.make('e', { kind: 'user', userId: EXT }), PRES)).resolves.toBeNull();
    w.ended.add(B);
    await withSwitch(true, async () => expect(await access.presentRole(w.make('b1', { kind: 'user', userId: B }), PRES)).toBeNull());
    await withSwitch(false, async () => expect(await access.presentRole(w.make('b2', { kind: 'user', userId: B }), PRES)).toBe('member'));
  });

  it('the platform admin is exempt from the team-row part only: no role, no join', async () => {
    const w = world();
    const access = new SocketRoomAccess({ rowQuery: w.rowQuery });
    w.team.set(ADMIN, 'I');
    await expect(access.presentRole(w.make('x', { kind: 'user', userId: ADMIN, isAdmin: true }), PRES)).resolves.toBe('member');
    w.members.delete(ADMIN);
    await expect(access.presentRole(w.make('y', { kind: 'user', userId: ADMIN, isAdmin: true }), PRES)).resolves.toBeNull();
  });

  it('FACT join: Task 20 B2 rule - never-member share recipient refused; own-work owner admitted; inactive member refused; ended follows the switch', async () => {
    const w = world();
    const access = new SocketRoomAccess({ rowQuery: w.rowQuery });
    const NEVER = '88888888-8888-4888-8888-888888888888';
    w.viewers.add(NEVER); // FMShared recipient, never on the team
    await expect(access.canViewFact(w.make('n', { kind: 'user', userId: NEVER }), FACT)).resolves.toBe(false);
    const OWN = '99999999-9999-4999-8999-999999999999';
    w.viewers.add(OWN); w.owner.id = OWN; w.assigned.add(OWN); // owner, session-assigned, no team row
    await expect(access.canViewFact(w.make('o', { kind: 'user', userId: OWN }), FACT)).resolves.toBe(true);
    w.team.set(A, 'I');
    await expect(access.canViewFact(w.make('a', { kind: 'user', userId: A }), FACT)).resolves.toBe(false);
    w.ended.add(B);
    await withSwitch(true, async () => expect(await access.canViewFact(w.make('b1', { kind: 'user', userId: B }), FACT)).toBe(false));
    await withSwitch(false, async () => expect(await access.canViewFact(w.make('b2', { kind: 'user', userId: B }), FACT)).toBe(true));
  });

  it('a lookup error refuses the join (fail closed) and caches nothing', async () => {
    const w = world();
    const access = new SocketRoomAccess({ rowQuery: w.rowQuery });
    const real = w.rowQuery.getMockImplementation()!;
    w.rowQuery.mockImplementation(async (sql: string, params: any[]) => {
      if (sql === PRESENT_STANDING_SQL || sql === CASE_OBJECTS_ACCESS_SQL.fact) return { success: false, error: 'db down' };
      return real(sql, params);
    });
    const b = w.make('b', { kind: 'user', userId: B, isAdmin: false });
    await expect(access.presentRole(b, PRES)).resolves.toBeNull();
    await expect(access.canViewFact(b, FACT)).resolves.toBe(false);
    w.rowQuery.mockImplementation(real);
    await expect(access.presentRole(b, PRES)).resolves.toBe('member');
    await expect(access.canViewFact(b, FACT)).resolves.toBe(true);
  });

  it('join and re-check agree for every state: whoever the join admits stays, whoever it refuses is evicted', async () => {
    for (const on of [true, false]) {
      await withSwitch(on, async () => {
        const states: Array<[string, (w: ReturnType<typeof world>) => void]> = [
          ['active', () => undefined],
          ['inactive row', (w) => w.team.set(A, 'I')],
          ['no row', (w) => w.team.delete(A)],
          ['ended', (w) => w.ended.add(A)],
          ['account off', (w) => w.accountOff.add(A)],
          ['not a member / viewer', (w) => { w.members.delete(A); w.viewers.delete(A); }],
        ];
        for (const [name, change] of states) {
          const w = world();
          const access = new SocketRoomAccess({ rowQuery: w.rowQuery });
          const sock = w.make(`s-${name}`, { kind: 'user', userId: A });
          sock.rooms.add(PROOM); sock.rooms.add(FROOM);
          change(w);
          const joinP = (await access.presentRole(w.make(`j-${name}`, { kind: 'user', userId: A }), PRES)) !== null;
          const joinF = await access.canViewFact(w.make(`k-${name}`, { kind: 'user', userId: A }), FACT);
          const { revoked: gone, failed } = await access.recheck(sock);
          expect(failed).toBe(0);
          expect({ name, on, p: !gone.some((r) => r.room === PROOM), f: !gone.some((r) => r.room === FROOM) }).toEqual({ name, on, p: joinP, f: joinF });
        }
      });
    }
  });
});

describe('socket-app: revocation of open Presentation and FACT comment rooms (Task 24)', () => {
  async function meeting() {
    const w = world();
    const host = w.make('sock-host', { kind: 'user', userId: HOST, isAdmin: false });
    const a = w.make('sock-a', { kind: 'user', userId: A, isAdmin: false });
    const b = w.make('sock-b', { kind: 'user', userId: B, isAdmin: false });
    const admin = w.make('sock-admin', { kind: 'user', userId: ADMIN, isAdmin: true });
    const ext = w.make('sock-ext', { kind: 'user', userId: EXT, isAdmin: false });
    const service = w.make('sock-svc', { kind: 'service' });
    for (const s of [host, a, b, admin, ext, service]) await w.gateway.handleConnection(s);
    for (const s of [host, a, b, admin]) {
      await w.gateway.handlePresentJoinRoom({ room: PROOM, nPresentid: PRES }, s);
      await w.gateway.handleFactSheetComment({ room: FROOM }, s);
      expect(s.rooms.has(PROOM)).toBe(true);
      expect(s.rooms.has(FROOM)).toBe(true);
    }
    await w.gateway.handlePresentJoinRoom({ room: PROOM, nPresentid: PRES }, ext);
    expect(ext.rooms.has(PROOM)).toBe(true);
    for (let n = 1; n <= 3; n++) await slide(w.server, n);
    return { ...w, host, a, b, admin, ext, service };
  }

  it('member made inactive (CASE-ACCESS-CHANGED for that member): out of both rooms at once, nothing later reaches them; the others get everything', async () => {
    const m = await meeting();
    m.team.set(A, 'I');
    await expect(m.gateway.recheckAccess([A])).resolves.toBe(2);
    expect(m.a.rooms.has(PROOM)).toBe(false);
    expect(m.a.rooms.has(FROOM)).toBe(false);
    expect(m.a.rooms.has(`U${A}`)).toBe(true); // notifications keep working
    expect(m.a.disconnect).not.toHaveBeenCalled();
    expect(revoked(m.a)).toEqual(expect.arrayContaining([
      { room: PROOM, nPresentid: PRES, nCaseid: CASE, reason: 'revoked' },
      { room: FROOM, nFSid: FACT, nCaseid: CASE, reason: 'revoked' },
    ]));
    // the room hears that A left; A's presence there is dropped
    expect(said(m.b, 'presentation')).toContainEqual({ event: 'USER-LEFT', data: { nUserid: A } });
    expect(m.redis.removeUser).toHaveBeenCalledWith(A, PROOM);
    for (let n = 4; n <= 6; n++) await slide(m.server, n);
    expect(slides(m.a)).toEqual([1, 2, 3]);
    expect(comments(m.a)).toEqual([1, 2, 3]);
    for (const s of [m.host, m.b, m.admin]) {
      expect(slides(s)).toEqual([1, 2, 3, 4, 5, 6]);
      expect(comments(s)).toEqual([1, 2, 3, 4, 5, 6]);
      expect(revoked(s)).toEqual([]);
    }
    expect(slides(m.ext)).toEqual([1, 2, 3, 4, 5, 6]);
    expect(m.service.leave).not.toHaveBeenCalled();
    expect(revoked(m.service)).toEqual([]);
  });

  it('C1: after eviction no comment reaches the person through ANY room (FACT room or own U room); active members, the owner and a new tab of the evicted person are checked too', async () => {
    const m = await meeting();
    const realtime = new RealtimeService(m.users, { rowQuery: m.rowQuery } as any);
    realtime.setServer(m.server);
    const everyone = [HOST, A, B, ADMIN];
    const comment = async (n: number) => realtime.emitCommentMsg({ nFSid: FACT, nCid: `c${n}`, n, cMsg: 'text', recipients: everyone });
    await comment(4);
    m.team.set(A, 'I');
    await m.gateway.recheckAccess([A]);
    const newTab = m.make('sock-a-2', { kind: 'user', userId: A, isAdmin: false });
    await m.gateway.handleConnection(newTab); // joins its own U room at connect
    expect(newTab.rooms.has(`U${A}`)).toBe(true);
    await comment(5);
    expect(comments(m.a)).toEqual([1, 2, 3, 4]);
    expect(comments(newTab)).toEqual([]);
    for (const s of [m.host, m.b, m.admin]) expect(comments(s)).toEqual([1, 2, 3, 4, 5]);
  });

  it('access limit passes while joined: the 60 s backstop evicts with reason ended (switch on)', async () => {
    jest.useFakeTimers();
    try {
      await withSwitch(true, async () => {
        const m = await meeting();
        m.gateway.afterInit(m.server);
        m.ended.add(A);
        await jest.advanceTimersByTimeAsync(59_999);
        expect(m.a.rooms.has(PROOM)).toBe(true);
        await jest.advanceTimersByTimeAsync(1);
        await m.gateway.recheckIdle();
        expect(m.a.rooms.has(PROOM)).toBe(false);
        expect(m.a.rooms.has(FROOM)).toBe(false);
        expect(revoked(m.a).map((r: any) => r.reason)).toEqual(['ended', 'ended']);
        await slide(m.server, 4);
        expect(slides(m.a)).toEqual([1, 2, 3]);
        for (const s of [m.host, m.b, m.admin, m.ext]) expect(slides(s)).toEqual([1, 2, 3, 4]);
        m.gateway.onModuleDestroy();
      });
    } finally {
      jest.useRealTimers();
    }
  });

  it('M2: with the switch off a passed access limit evicts no one from P or FACT', async () => {
    await withSwitch(false, async () => {
      const m = await meeting();
      m.ended.add(A);
      await expect(m.gateway.recheckAccess([])).resolves.toBe(0);
      expect(m.a.rooms.has(PROOM)).toBe(true);
      expect(m.a.rooms.has(FROOM)).toBe(true);
    });
  });

  it('a member removed from the presentation leaves the P room only (external member too); a fact viewer who lost the fact leaves FACT only', async () => {
    const m = await meeting();
    m.members.delete(B);
    m.members.delete(EXT);
    m.viewers.delete(A);
    await m.gateway.recheckAccess([]);
    expect(m.b.rooms.has(PROOM)).toBe(false);
    expect(m.b.rooms.has(FROOM)).toBe(true);
    expect(m.ext.rooms.has(PROOM)).toBe(false);
    expect(m.a.rooms.has(PROOM)).toBe(true);
    expect(m.a.rooms.has(FROOM)).toBe(false);
    expect(m.host.rooms.has(PROOM)).toBe(true);
    expect(m.admin.rooms.has(PROOM)).toBe(true);
  });

  it('account set inactive: out of both rooms', async () => {
    const m = await meeting();
    m.accountOff.add(B);
    m.team.set(B, 'I'); // FACT standing follows the team row
    await m.gateway.recheckAccess([B]);
    expect(m.b.rooms.has(PROOM)).toBe(false);
    expect(m.b.rooms.has(FROOM)).toBe(false);
  });

  it('reactivated: the person re-joins through the normal join check and receives again', async () => {
    const m = await meeting();
    m.team.set(A, 'I');
    await m.gateway.recheckAccess([A]);
    await m.gateway.handlePresentJoinRoom({ room: PROOM, nPresentid: PRES }, m.a);
    await m.gateway.handleFactSheetComment({ room: FROOM }, m.a);
    expect(m.a.rooms.has(PROOM)).toBe(false); // still inactive: the join check refuses
    expect(m.a.rooms.has(FROOM)).toBe(false);
    m.team.set(A, 'A');
    await m.gateway.handlePresentJoinRoom({ room: PROOM, nPresentid: PRES }, m.a);
    await m.gateway.handleFactSheetComment({ room: FROOM }, m.a);
    expect(m.a.rooms.has(PROOM)).toBe(true);
    expect(m.a.rooms.has(FROOM)).toBe(true);
    await slide(m.server, 4);
    expect(slides(m.a)).toEqual([1, 2, 3, 4]);
  });

  it('a lookup error keeps everyone in the rooms (keep and retry), and the next pass evicts', async () => {
    const m = await meeting();
    m.team.set(A, 'I');
    const real = m.rowQuery.getMockImplementation()!;
    m.rowQuery.mockImplementation(async (sql: string, params: any[]) => {
      if (sql === PRESENT_STANDING_SQL || sql === CASE_OBJECTS_ACCESS_SQL.fact) throw new Error('db down');
      return real(sql, params);
    });
    await expect(m.gateway.recheckAccess([])).resolves.toBe(0);
    for (const s of [m.a, m.b, m.host]) { expect(s.rooms.has(PROOM)).toBe(true); expect(s.rooms.has(FROOM)).toBe(true); }
    m.rowQuery.mockImplementation(real);
    await expect(m.gateway.recheckAccess([])).resolves.toBe(2);
    expect(m.a.rooms.has(PROOM)).toBe(false);
    expect(m.b.rooms.has(PROOM)).toBe(true);
  });

  it('the Kafka consumer hands the named users to the gateway; a message that is not one re-checks no one', async () => {
    const gateway = { recheckAccess: jest.fn(async () => 0) };
    const stub: any = {};
    const ctrl = new SocketController(stub, stub, stub, stub, stub, stub, stub, gateway as any);
    await ctrl.onCaseAccessChanged({ nCaseid: CASE, userIds: [A.toUpperCase(), 'nope'] });
    expect(gateway.recheckAccess).toHaveBeenCalledWith([A]);
    await ctrl.onCaseAccessChanged({ nCaseid: CASE });
    expect(gateway.recheckAccess).toHaveBeenLastCalledWith([]);
    gateway.recheckAccess.mockClear();
    await ctrl.onCaseAccessChanged('garbage');
    expect(gateway.recheckAccess).not.toHaveBeenCalled();
    expect(CASE_ACCESS_CHANGED_TOPIC).toBe('CASE-ACCESS-CHANGED');
  });
});

describe('socket-app re-check queue (Task 24 fix round 1, I3)', () => {
  const tick = (ms: number) => new Promise((r) => setTimeout(r, ms));

  it('a burst of 50 announces during a pass gives at most 2 passes; every Kafka handler call returns before the pass ends', async () => {
    const w = world();
    const a = w.make('sock-a', { kind: 'user', userId: A, isAdmin: false });
    await w.gateway.handleConnection(a);
    await w.gateway.handlePresentJoinRoom({ room: PROOM, nPresentid: PRES }, a);
    let release!: () => void;
    const gate = new Promise<void>((r) => { release = r; });
    let blocked = true;
    const real = w.rowQuery.getMockImplementation()!;
    w.rowQuery.mockImplementation(async (sql: string, params: any[]) => { if (blocked) await gate; return real(sql, params); });
    const passes = jest.spyOn(w.gateway as any, 'recheckNow');
    const stub: any = {};
    const ctrl = new SocketController(stub, stub, stub, stub, stub, stub, stub, w.gateway);
    for (let i = 0; i < 50; i++) {
      const outcome = await Promise.race([ctrl.onCaseAccessChanged({ nCaseid: CASE, userIds: i % 3 ? [A] : [] }).then(() => 'returned'), tick(200).then(() => 'blocked')]);
      expect(outcome).toBe('returned');
    }
    expect(passes).toHaveBeenCalledTimes(1); // still blocked in the first pass
    w.team.set(A, 'I');
    blocked = false;
    release();
    await w.gateway.recheckIdle();
    expect(passes).toHaveBeenCalledTimes(2); // the 49 others merged into ONE pending pass
    expect(passes.mock.calls[1][0]).toEqual([]); // "everyone" wins the merge
    expect(a.rooms.has(PROOM)).toBe(false); // and the merged pass did its work
  });

  it('named users merge into one pass for their union; the 60 s timer adds no pass while one is pending', async () => {
    jest.useFakeTimers();
    try {
      const w = world();
      w.gateway.afterInit(w.server);
      let release!: () => void;
      const gate = new Promise<void>((r) => { release = r; });
      const passes = jest.spyOn(w.gateway as any, 'recheckNow');
      const s = w.make('sock-b', { kind: 'user', userId: B, isAdmin: false });
      s.rooms.add(PROOM);
      const real = w.rowQuery.getMockImplementation()!;
      w.rowQuery.mockImplementation(async (sql: string, params: any[]) => { await gate; return real(sql, params); });
      void w.gateway.recheckAccess([B]);
      void w.gateway.recheckAccess([A]);
      void w.gateway.recheckAccess([HOST]);
      await jest.advanceTimersByTimeAsync(180_000); // three timer ticks during the blocked pass
      release();
      await w.gateway.recheckIdle();
      expect(passes.mock.calls.length).toBeLessThanOrEqual(2);
      w.gateway.onModuleDestroy();
    } finally {
      jest.useRealTimers();
    }
  });
});
