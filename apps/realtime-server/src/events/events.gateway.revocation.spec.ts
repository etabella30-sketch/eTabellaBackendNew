import { SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL, SESSIONS_LIST_ACCESS_SQL } from '@app/permissions';
import { CASE_ACCESS_CHANGED_TOPIC } from '@app/global/case-access';
import { EventsGateway } from './events.gateway';
import { UsersService } from '../services/users/users.service';
import { ACCESS_REVOKED_EVENT, ENDED_SESSIONS_SQL } from './realtime-access-sweep';
import { SESSION_ACCESS_SQL } from './realtime-socket-access';
import { FEED_SESSION_CASE_SQL } from './realtime-feed-rule';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { AuthEventsController } from '../controllers/auth-events/auth-events.controller';

/*
 * Task 24, Part B (realtime-server): a person whose access ends while their socket is in a live session room stops
 * receiving that room's broadcasts; everyone else in the room, the admin and the service / box sockets keep receiving
 * every line with no gap; the person can come back through the normal join check once reactivated.
 * The database is a small in-memory world answering the join text and the re-check texts by who is allowed.
 */

const A = '11111111-1111-4111-8111-111111111111'; // member, made inactive
const B = '22222222-2222-4222-8222-222222222222'; // member
const C = '33333333-3333-4333-8333-333333333333'; // assignee only
const ADMIN = '44444444-4444-4444-8444-444444444444';
const SES = 'abcdef12-3456-4abc-8def-abcdef123456';
const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

function world() {
  const allowed = new Set<string>([A, B, C]);
  const ended = new Set<string>();
  /** Realtime card: people whose old code RT is denied with its switch on in the case. */
  const rtRefused = new Set<string>();
  const rowQuery = jest.fn(async (sql: string, params: any[]) => {
    if (sql === FEED_SESSION_CASE_SQL) return { success: true, data: [{ nCaseid: CASE }] };
    if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: true }] };
    if (sql === SESSION_ACCESS_SQL) return { success: true, data: allowed.has(params[1]) && !ended.has(params[1]) ? [{ '?column?': 1 }] : [] };
    if (sql === SESSIONS_LIST_ACCESS_SQL || sql === SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL) {
      // the limit-off text (CASE_ACCESS_ENFORCE off) has no ended test
      const ok = allowed.has(params[1]) && (sql === SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL || !ended.has(params[1]));
      return { success: true, data: ok ? (params[0] as string[]).map(nSesid => ({ nSesid })) : [] };
    }
    if (sql === ENDED_SESSIONS_SQL) return { success: true, data: ended.has(params[1]) ? (params[0] as string[]).map(nSesid => ({ nSesid, nCaseid: CASE })) : [] };
    throw new Error(`unexpected sql ${sql}`);
  });
  const executeRef = jest.fn(async (_name: string, p: { nMasterid: string }) => {
    const codes = rtRefused.has(p.nMasterid) ? ['RT'] : [];
    return { success: true, data: [[{ jPermission: codes, jEnforced: codes }]] };
  });

  const sockets = new Map<string, any>();
  const server: any = {
    sockets: { sockets },
    to: (room: string) => ({
      emit: (event: string, payload: any) => {
        for (const s of sockets.values()) if (s.rooms.has(room)) s.inbox.push({ event, payload });
      },
    }),
    in: () => ({ allSockets: async () => new Set(), fetchSockets: async () => [] }),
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
  const feed = {
    sanitizeLineCodes: (codes: any) => codes, feedReceive: jest.fn(), refreshReceive: jest.fn(),
    checkSessionExists: jest.fn().mockReturnValue(true), streamSessionData: jest.fn(),
  };
  const gateway = new EventsGateway(
    { stopDemoStream: jest.fn() } as any, {} as any, { joiningLog: jest.fn() } as any, new UsersService(), {} as any,
    {} as any, feed as any, {} as any, { rowQuery, executeRef } as any,
  );
  gateway.server = server;
  (gateway as any).logger = { log: jest.fn(), warn: jest.fn(), error: jest.fn(), fatal: jest.fn(), verbose: jest.fn() };
  return { gateway, server, sockets, make, allowed, ended, rtRefused, rowQuery };
}

const lines = (s: any) => s.inbox.filter((m: any) => m.event === 'message').map((m: any) => m.payload.p);
const revoked = (s: any) => s.inbox.filter((m: any) => m.event === ACCESS_REVOKED_EVENT).map((m: any) => m.payload);

async function line(gateway: EventsGateway, p: number) {
  await gateway.ingestTcpData({ date: SES, p, d: [] });
}

beforeAll(() => {
  jest.spyOn(console, 'log').mockImplementation(() => { });
  jest.spyOn(console, 'error').mockImplementation(() => { });
});
afterAll(() => jest.restoreAllMocks());

describe('realtime-server: revocation of open session rooms (Task 24)', () => {
  async function hearing() {
    const w = world();
    const a = w.make('sock-a', { kind: 'user', userId: A, isAdmin: false });
    const b = w.make('sock-b', { kind: 'user', userId: B, isAdmin: false });
    const c = w.make('sock-c', { kind: 'user', userId: C, isAdmin: false });
    const admin = w.make('sock-admin', { kind: 'user', userId: ADMIN, isAdmin: true });
    const service = w.make('sock-svc', { kind: 'service' });
    for (const s of [a, b, c, admin, service]) await w.gateway.handleConnection(s); // user sockets get their U room here
    for (const s of [a, b, c, admin]) await w.gateway.handleJoinRoom({ room: `S${SES}`, nSesid: SES }, s);
    for (const s of [a, b, c, admin]) expect(s.rooms.has(`S${SES}`)).toBe(true);
    for (let p = 1; p <= 3; p++) await line(w.gateway, p);
    return { ...w, a, b, c, admin, service };
  }

  it('member made inactive (CASE-ACCESS-CHANGED for that member): evicted at once, no later line reaches them; the others get every line', async () => {
    const h = await hearing();
    h.allowed.delete(A);
    await h.gateway.recheckAccess([A]);
    expect(h.a.rooms.has(`S${SES}`)).toBe(false);
    expect(revoked(h.a)).toEqual([{ room: `S${SES}`, nSesid: SES, nCaseid: '', reason: 'revoked' }]);
    for (let p = 4; p <= 6; p++) await line(h.gateway, p);
    expect(lines(h.a)).toEqual([1, 2, 3]);
    for (const s of [h.b, h.c, h.admin]) expect(lines(s)).toEqual([1, 2, 3, 4, 5, 6]);
    for (const s of [h.b, h.c, h.admin, h.service]) expect(revoked(s)).toEqual([]);
    expect(h.service.leave).not.toHaveBeenCalled();
    expect(h.a.disconnect).not.toHaveBeenCalled(); // its own U room stays: notifications keep working
    // only A was asked about: the event names one user
    // (the join-time reads are left out: the access rule and the Realtime card's live feed rule)
    const joinReads = [SESSION_ACCESS_SQL, FEED_SESSION_CASE_SQL, ACTIVE_MEMBER_SQL];
    expect(h.rowQuery.mock.calls.filter(c => !joinReads.includes(c[0])).map(c => c[1][1])).toEqual([A]);
  });

  it('Realtime card: Open the live feed refused while in the room (RT denied, switch on): the next pass evicts with reason permission; the others get every line', async () => {
    const h = await hearing();
    h.rtRefused.add(B);
    await h.gateway.recheckAccess([B]);
    expect(h.b.rooms.has(`S${SES}`)).toBe(false);
    expect(revoked(h.b)).toEqual([{ room: `S${SES}`, nSesid: SES, nCaseid: CASE, reason: 'permission' }]);
    for (let p = 4; p <= 6; p++) await line(h.gateway, p);
    expect(lines(h.b)).toEqual([1, 2, 3]);
    for (const s of [h.a, h.c, h.admin]) expect(lines(s)).toEqual([1, 2, 3, 4, 5, 6]);
    // and a new join is refused while it lasts; a super admin is never asked
    await h.gateway.handleJoinRoom({ room: `S${SES}`, nSesid: SES }, h.b);
    expect(h.b.rooms.has(`S${SES}`)).toBe(false);
    h.rtRefused.delete(B);
    await h.gateway.handleJoinRoom({ room: `S${SES}`, nSesid: SES }, h.b);
    expect(h.b.rooms.has(`S${SES}`)).toBe(true);
  });

  it('access limit passes while joined: the 60 s backstop evicts with reason ended; the others are not interrupted', async () => {
    jest.useFakeTimers();
    try {
      const h = await hearing();
      h.gateway.afterInit(h.server);
      h.ended.add(A);
      const prev = process.env.CASE_ACCESS_ENFORCE;
      process.env.CASE_ACCESS_ENFORCE = 'true';
      try {
        await jest.advanceTimersByTimeAsync(59_999);
        expect(h.a.rooms.has(`S${SES}`)).toBe(true);
        await jest.advanceTimersByTimeAsync(1);
        await (h.gateway as any).accessSweep.idle();
      } finally {
        if (prev === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = prev;
      }
      expect(h.a.rooms.has(`S${SES}`)).toBe(false);
      expect(revoked(h.a)).toEqual([{ room: `S${SES}`, nSesid: SES, nCaseid: CASE, reason: 'ended' }]);
      for (let p = 4; p <= 5; p++) await line(h.gateway, p);
      expect(lines(h.a)).toEqual([1, 2, 3]);
      for (const s of [h.b, h.c, h.admin]) expect(lines(s)).toEqual([1, 2, 3, 4, 5]);
      (h.gateway as any).onModuleDestroy();
    } finally {
      jest.useRealTimers();
    }
  });

  it('reactivated: the person re-joins through the normal join check and receives again', async () => {
    const h = await hearing();
    h.allowed.delete(A);
    await h.gateway.recheckAccess([A]);
    await h.gateway.handleJoinRoom({ room: `S${SES}`, nSesid: SES }, h.a);
    expect(h.a.rooms.has(`S${SES}`)).toBe(false); // still inactive: the join check refuses
    h.allowed.add(A);
    await h.gateway.handleJoinRoom({ room: `S${SES}`, nSesid: SES }, h.a);
    expect(h.a.rooms.has(`S${SES}`)).toBe(true);
    await line(h.gateway, 4);
    expect(lines(h.a)).toEqual([1, 2, 3, 4]);
  });

  it('a lookup error keeps everyone in the room (keep and retry), and the next pass evicts', async () => {
    const h = await hearing();
    h.allowed.delete(A);
    const real = h.rowQuery.getMockImplementation()!;
    h.rowQuery.mockImplementation(async (sql: string, params: any[]) => {
      if (sql === SESSIONS_LIST_ACCESS_SQL || sql === SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL) throw new Error('db down');
      return real(sql, params);
    });
    await h.gateway.recheckAccess([]);
    for (const s of [h.a, h.b, h.c]) expect(s.rooms.has(`S${SES}`)).toBe(true);
    h.rowQuery.mockImplementation(real);
    await h.gateway.recheckAccess([]);
    expect(h.a.rooms.has(`S${SES}`)).toBe(false);
    expect(h.b.rooms.has(`S${SES}`)).toBe(true);
  });

  it('the Kafka consumer hands the named users to the gateway; a message that is not one re-checks no one', async () => {
    const gateway = { recheckAccess: jest.fn(async () => 0), endOtherDevices: jest.fn() };
    const ctrl = new AuthEventsController(gateway as any);
    await ctrl.onCaseAccessChanged({ nCaseid: CASE, userIds: [A.toUpperCase(), 'nope'] });
    expect(gateway.recheckAccess).toHaveBeenCalledWith([A]);
    await ctrl.onCaseAccessChanged({ nCaseid: CASE });
    expect(gateway.recheckAccess).toHaveBeenLastCalledWith([]);
    gateway.recheckAccess.mockClear();
    await ctrl.onCaseAccessChanged('garbage');
    expect(gateway.recheckAccess).not.toHaveBeenCalled();
    expect(CASE_ACCESS_CHANGED_TOPIC).toBe('CASE-ACCESS-CHANGED');
  });

  it('fix round 1 (M4): /edge device sockets never enter the pass, even in an S room with a revoked-looking user', async () => {
    // A real socket.io Server: the root namespace and /edge are separate namespaces with their own socket maps.
    const { Server } = await import('socket.io');
    const io = new Server();
    try {
      const h = await hearing();
      const root = io.sockets.sockets as Map<string, any>;
      for (const [id, s] of h.sockets) root.set(id, s);
      const edgeRooms = new Set<string>(['edge-1', `S${SES}`]);
      const device: any = {
        id: 'edge-1', rooms: edgeRooms, data: { kind: 'user', userId: A, isAdmin: false },
        leave: jest.fn((r: string) => edgeRooms.delete(r)), emit: jest.fn(), disconnect: jest.fn(),
      };
      (io.of('/edge').sockets as Map<string, any>).set(device.id, device);
      h.gateway.server = Object.assign(io, { to: h.server.to }) as any;

      const swept: any[][] = [];
      const sweep = (h.gateway as any).accessSweep;
      const real = sweep.sweepOnce.bind(sweep);
      jest.spyOn(sweep, 'sweepOnce').mockImplementation((list: any, users: any) => { swept.push([...list]); return real(list, users); });

      expect((h.gateway as any).localSockets()).not.toContain(device);
      h.allowed.delete(A);
      await h.gateway.recheckAccess([]);
      expect(swept).toHaveLength(1);
      expect(swept[0]).not.toContain(device);
      expect(swept[0]).toContain(h.a);
      expect(h.a.rooms.has(`S${SES}`)).toBe(false); // the root-namespace socket of A is evicted
      expect(device.leave).not.toHaveBeenCalled();
      expect(device.emit).not.toHaveBeenCalled();
      expect(edgeRooms.has(`S${SES}`)).toBe(true);
    } finally {
      // fakes in the maps; the Server was never attached to an HTTP server, so there is nothing else to close
      for (const nsp of [io.sockets, io.of('/edge')]) (nsp.sockets as Map<string, any>).clear();
    }
  });

  it('fix round 1 (I3): the Kafka handler queues the pass and returns before it ends (the consumer never waits on a re-check)', async () => {
    let release!: () => void;
    const gate = new Promise<number>((r) => { release = () => r(0); });
    const gateway = { recheckAccess: jest.fn(() => gate), endOtherDevices: jest.fn() };
    const ctrl = new AuthEventsController(gateway as any);
    const outcome = await Promise.race([
      ctrl.onCaseAccessChanged({ nCaseid: CASE, userIds: [A] }).then(() => 'returned'),
      new Promise((r) => setTimeout(() => r('blocked'), 200)),
    ]);
    expect(outcome).toBe('returned');
    expect(gateway.recheckAccess).toHaveBeenCalledWith([A]);
    release();
  });
});
