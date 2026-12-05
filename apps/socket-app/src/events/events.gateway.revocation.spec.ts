import { CASE_ACCESS_STATE_BATCH_SQL, CASE_OF_REF_SQL, CASES_LIST_AUDIENCE_LIMIT_OFF_SQL, CASES_LIST_AUDIENCE_SQL } from '@app/permissions';
import { CASE_ACCESS_CHANGED_TOPIC } from '@app/global/case-access';
import { EventsGateway } from './events.gateway';
import { UsersService } from '../services/users/users.service';
import { ACCESS_REVOKED_EVENT, FACT_VIEW_SQL, PRESENT_ROLE_SQL, SocketRoomAccess, caseStandingSql } from './socket-room-access';
import { SocketController } from '../controllers/socket.controller';

/*
 * Task 24, Part B (socket-app): a person whose access to a case ends while their socket sits in a Presentation room
 * (P<nPresentid>) or a FACT comment room (FACT_<nFSid>) of that case is taken out of the room; the host, the other
 * members, the platform admin and service sockets keep receiving; the person can come back through the normal join
 * check once reactivated. Case standing (an active team row or a session assignment, the CASES_LIST_AUDIENCE rule) is
 * now part of the join check as well, so an evicted person cannot simply re-join.
 * The database is a small in-memory world answering the role / view texts and the standing texts by who is allowed.
 */

const HOST = '11111111-1111-4111-8111-111111111111';
const A = '22222222-2222-4222-8222-222222222222'; // member, made inactive
const B = '33333333-3333-4333-8333-333333333333'; // member
const ADMIN = '44444444-4444-4444-8444-444444444444'; // platform admin, a presentation member with no team row
const PRES = '55555555-5555-4555-8555-555555555555';
const FACT = '66666666-6666-4666-8666-666666666666';
const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const PROOM = `P${PRES}`;
const FROOM = `FACT_${FACT}`;

function world() {
  const standing = new Set<string>([HOST, A, B]); // active team row in CASE
  const ended = new Set<string>();
  const members = new Set<string>([A, B, ADMIN]);
  const viewers = new Set<string>([HOST, A, B, ADMIN]);
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === PRESENT_ROLE_SQL) {
      return { success: true, data: params[0] === PRES ? [{ isHost: params[1] === HOST, isMember: members.has(params[1]) }] : [] };
    }
    if (sql === FACT_VIEW_SQL) return { success: true, data: params[0] === FACT && viewers.has(params[1]) ? [{ '?column?': 1 }] : [] };
    if (sql === CASE_OF_REF_SQL.present) return { success: true, data: params[0] === PRES ? [{ nCaseid: CASE }] : [] };
    if (sql === CASE_OF_REF_SQL.fact) return { success: true, data: params[0] === FACT ? [{ nCaseid: CASE }] : [] };
    if (sql === CASES_LIST_AUDIENCE_SQL || sql === CASES_LIST_AUDIENCE_LIMIT_OFF_SQL) {
      const ok = standing.has(params[1]) && (sql === CASES_LIST_AUDIENCE_LIMIT_OFF_SQL || !ended.has(params[1]));
      return { success: true, data: ok ? (params[0] as string[]).map(nCaseid => ({ nCaseid })) : [] };
    }
    if (sql === CASE_ACCESS_STATE_BATCH_SQL) {
      return { success: true, data: (params[1] as string[]).map(nCaseid => ({ nCaseid, bMember: true, bEnded: ended.has(params[0]) })) };
    }
    throw new Error(`unexpected sql ${sql}`);
  });

  const sockets = new Map<string, any>();
  const server: any = {
    sockets: { sockets },
    to: (room: string) => ({
      emit: (event: string, payload: any) => {
        for (const s of sockets.values()) if (s.rooms.has(room)) s.inbox.push({ event, payload });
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
  return { gateway, server, sockets, make, standing, ended, members, viewers, rowQuery, redis, users };
}

const said = (s: any, event: string) => s.inbox.filter((m: any) => m.event === event).map((m: any) => m.payload);
const revoked = (s: any) => said(s, ACCESS_REVOKED_EVENT);

async function slide(server: any, n: number) {
  server.to(PROOM).emit('presentation', { event: 'POSITION', data: { n } });
  server.to(FROOM).emit('factsheet-comments', { n });
}
const slides = (s: any) => said(s, 'presentation').filter((p: any) => p.event === 'POSITION').map((p: any) => p.data.n);
const comments = (s: any) => said(s, 'factsheet-comments').map((p: any) => p.n);

beforeAll(() => {
  jest.spyOn(console, 'log').mockImplementation(() => { });
  jest.spyOn(console, 'error').mockImplementation(() => { });
});
afterAll(() => jest.restoreAllMocks());

describe('socket-app: join checks include case standing (Task 24)', () => {
  it('the standing text follows the switch: CASES_LIST_AUDIENCE_SQL when enforced, the limit-off text otherwise', () => {
    expect(caseStandingSql(true)).toBe(CASES_LIST_AUDIENCE_SQL);
    expect(caseStandingSql(false)).toBe(CASES_LIST_AUDIENCE_LIMIT_OFF_SQL);
  });

  it('a presentation member or fact viewer with no standing in the case cannot join; the admin needs no team row', async () => {
    const w = world();
    const access = new SocketRoomAccess({ rowQuery: w.rowQuery });
    w.standing.delete(A);
    const a = w.make('a', { kind: 'user', userId: A, isAdmin: false });
    const admin = w.make('adm', { kind: 'user', userId: ADMIN, isAdmin: true });
    await expect(access.presentRole(a, PRES)).resolves.toBeNull();
    await expect(access.canViewFact(a, FACT)).resolves.toBe(false);
    await expect(access.presentRole(admin, PRES)).resolves.toBe('member');
    await expect(access.canViewFact(admin, FACT)).resolves.toBe(true);
  });

  it('a standing lookup error refuses the join (fail closed) and caches nothing', async () => {
    const w = world();
    const access = new SocketRoomAccess({ rowQuery: w.rowQuery });
    const real = w.rowQuery.getMockImplementation()!;
    w.rowQuery.mockImplementation(async (sql: string, params: any[]) => {
      if (sql === CASE_OF_REF_SQL.present) return { success: false, error: 'db down' };
      return real(sql, params);
    });
    const b = w.make('b', { kind: 'user', userId: B, isAdmin: false });
    await expect(access.presentRole(b, PRES)).resolves.toBeNull();
    w.rowQuery.mockImplementation(real);
    await expect(access.presentRole(b, PRES)).resolves.toBe('member');
  });
});

describe('socket-app: revocation of open Presentation and FACT comment rooms (Task 24)', () => {
  async function meeting() {
    const w = world();
    const host = w.make('sock-host', { kind: 'user', userId: HOST, isAdmin: false });
    const a = w.make('sock-a', { kind: 'user', userId: A, isAdmin: false });
    const b = w.make('sock-b', { kind: 'user', userId: B, isAdmin: false });
    const admin = w.make('sock-admin', { kind: 'user', userId: ADMIN, isAdmin: true });
    const service = w.make('sock-svc', { kind: 'service' });
    for (const s of [host, a, b, admin, service]) await w.gateway.handleConnection(s);
    for (const s of [host, a, b, admin]) {
      await w.gateway.handlePresentJoinRoom({ room: PROOM, nPresentid: PRES }, s);
      await w.gateway.handleFactSheetComment({ room: FROOM }, s);
      expect(s.rooms.has(PROOM)).toBe(true);
      expect(s.rooms.has(FROOM)).toBe(true);
    }
    for (let n = 1; n <= 3; n++) await slide(w.server, n);
    return { ...w, host, a, b, admin, service };
  }

  it('member made inactive (CASE-ACCESS-CHANGED for that member): out of both rooms at once, nothing later reaches them; the others get everything', async () => {
    const m = await meeting();
    m.standing.delete(A);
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
    expect(m.service.leave).not.toHaveBeenCalled();
    expect(revoked(m.service)).toEqual([]);
  });

  it('access limit passes while joined: the 60 s backstop evicts with reason ended', async () => {
    jest.useFakeTimers();
    const prev = process.env.CASE_ACCESS_ENFORCE;
    process.env.CASE_ACCESS_ENFORCE = 'true';
    try {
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
      for (const s of [m.host, m.b, m.admin]) expect(slides(s)).toEqual([1, 2, 3, 4]);
      m.gateway.onModuleDestroy();
    } finally {
      if (prev === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = prev;
      jest.useRealTimers();
    }
  });

  it('a member removed from the presentation leaves the P room only; a fact viewer who lost the fact leaves FACT only', async () => {
    const m = await meeting();
    m.members.delete(B);
    m.viewers.delete(A);
    await m.gateway.recheckAccess([]);
    expect(m.b.rooms.has(PROOM)).toBe(false);
    expect(m.b.rooms.has(FROOM)).toBe(true);
    expect(m.a.rooms.has(PROOM)).toBe(true);
    expect(m.a.rooms.has(FROOM)).toBe(false);
    expect(m.host.rooms.has(PROOM)).toBe(true);
    expect(m.admin.rooms.has(PROOM)).toBe(true);
  });

  it('reactivated: the person re-joins through the normal join check and receives again', async () => {
    const m = await meeting();
    m.standing.delete(A);
    await m.gateway.recheckAccess([A]);
    await m.gateway.handlePresentJoinRoom({ room: PROOM, nPresentid: PRES }, m.a);
    await m.gateway.handleFactSheetComment({ room: FROOM }, m.a);
    expect(m.a.rooms.has(PROOM)).toBe(false); // still inactive: the join check refuses
    expect(m.a.rooms.has(FROOM)).toBe(false);
    m.standing.add(A);
    await m.gateway.handlePresentJoinRoom({ room: PROOM, nPresentid: PRES }, m.a);
    await m.gateway.handleFactSheetComment({ room: FROOM }, m.a);
    expect(m.a.rooms.has(PROOM)).toBe(true);
    expect(m.a.rooms.has(FROOM)).toBe(true);
    await slide(m.server, 4);
    expect(slides(m.a)).toEqual([1, 2, 3, 4]);
  });

  it('a lookup error keeps everyone in the rooms (keep and retry), and the next pass evicts', async () => {
    const m = await meeting();
    m.standing.delete(A);
    const real = m.rowQuery.getMockImplementation()!;
    m.rowQuery.mockImplementation(async (sql: string, params: any[]) => {
      if (sql === CASES_LIST_AUDIENCE_SQL || sql === CASES_LIST_AUDIENCE_LIMIT_OFF_SQL) throw new Error('db down');
      return real(sql, params);
    });
    await expect(m.gateway.recheckAccess([])).resolves.toBe(0);
    for (const s of [m.a, m.b, m.host]) expect(s.rooms.has(PROOM)).toBe(true);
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
