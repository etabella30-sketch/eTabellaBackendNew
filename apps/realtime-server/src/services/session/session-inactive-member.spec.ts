import { ForbiddenException, NotFoundException } from '@nestjs/common';
import { FeedController } from '../../controllers/feed/feed.controller';
import { SessionController } from '../../controllers/session/session.controller';
import { TranscriptController } from '../../controllers/transcript/transcript.controller';
import { EventsGateway } from '../../events/events.gateway';
import { FEED_SESSION_CASE_SQL } from '../../events/realtime-feed-rule';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { assertCallerCanDownloadExport, EXPORT_CALLER_ACCOUNT_SQL, EXPORT_FILE_SCOPE_SQL } from '../export/export-file-access';
import { callerCanReadTranscriptFile, TRANSCRIPT_SESSION_BY_ID_SQL, TRANSCRIPT_SESSIONS_BY_PATH_SQL } from '../transcript/transcript-access';
import { UsersService } from '../users/users.service';
import { assertCanAddQuickMark, QUICK_MARK_SESSION_SQL } from './quick-mark-gate';
import { callerCanSeeSession, CASE_SESSIONS_AUDIENCE_SQL, CASE_SESSIONS_SCOPE_SQL, CASES_SESSIONS_SCOPE_SQL, LIVE_SESSIONS_SQL } from './session-access-gate';
import { SessionService } from './session.service';
import { answerSessionRule, isActiveOnlyRule, sessionRuleRowQuery, SessionRuleWorld } from './session-rule-world-spec';

/*
 * Task 20 fix round 2, F1 (owner 2026-12-05 "Yes, refuse those too"): an inactive TeamRelation row ALONE no longer
 * opens a session by id, reads its transcript, lists a case's sessions or joins its live socket. Active members, people
 * assigned to the session (RSessionDetail), platform admins and the ended test are unchanged. The database is a
 * stand-in that answers the session rule texts from the world below (session-rule-world-spec.ts): it applies the
 * active test only when the text carries it, so a route still on an any-status text lets INACTIVE through and fails.
 * One describe per caller family; the caller list is in task-20-report.md "Fix round 2 / F1".
 */

const CASE = 'c1111111-1111-4111-8111-111111111111';
const OTHER_CASE = 'c2222222-2222-4222-8222-222222222222';
const S1 = 'a1111111-1111-4111-8111-111111111111'; // a session of CASE
const S2 = 'a1111111-1111-4111-8111-111111111112'; // another session of CASE
const S_OTHER = 'a2222222-2222-4222-8222-222222222222'; // a session of OTHER_CASE

const ACTIVE = '11111111-1111-4111-8111-111111111111'; // CASE row 'A'
const INACTIVE = '22222222-2222-4222-8222-222222222222'; // CASE row 'I', no assignment
const INACTIVE_ASSIGNED = '33333333-3333-4333-8333-333333333333'; // CASE row 'I', assigned to S2
const ENDED = '44444444-4444-4444-8444-444444444444'; // CASE row 'A', access ended
const ADMIN = '55555555-5555-4555-8555-555555555555'; // platform admin, on no team
const REMOVED_ASSIGNED = '88888888-8888-4888-8888-888888888888'; // no team row in CASE, assigned to S2 (Task 30 fix round 2, N1)

const WORLD: SessionRuleWorld = {
  sessions: { [S1]: { nCaseid: CASE }, [S2]: { nCaseid: CASE }, [S_OTHER]: { nCaseid: OTHER_CASE } },
  team: [
    { nUserid: ACTIVE, nCaseid: CASE, cStatus: 'A' },
    { nUserid: INACTIVE, nCaseid: CASE, cStatus: 'I' },
    { nUserid: INACTIVE_ASSIGNED, nCaseid: CASE, cStatus: 'I' },
    { nUserid: ENDED, nCaseid: CASE, cStatus: 'A' },
  ],
  assigned: [{ nUserid: INACTIVE_ASSIGNED, nSesid: S2 }, { nUserid: REMOVED_ASSIGNED, nSesid: S2 }],
  ended: [{ nUserid: ENDED, nCaseid: CASE }],
};

const user = (userId: string, isAdmin = false) => ({ userId, isAdmin });
const req = (u: any) => ({ user: u }) as any;

describe('F1 sessions-by-case: session/getSessionsByCaseId, transcript/session_combo, session/getSessionsByCaseIds', () => {
  const SESSION_ROWS = [{ nSesid: S1, cName: 'secret 1', nCaseid: CASE }, { nSesid: S2, cName: 'secret 2', nCaseid: CASE }];

  /** Task 30 fix round 2 (N1): CASE_SESSIONS_SCOPE_SQL answered from WORLD (active row?; live assigned sessions of the case). */
  function scope(text: string, params: any[]): { success: boolean; error?: string; data?: any[] } {
    // Task 31 (N1 for getSessionsByCaseIds): the batch form, one row per case of $1.
    if (text === CASES_SESSIONS_SCOPE_SQL) {
      const nUserid = String(params[1]).toLowerCase();
      return { success: true, data: (params[0] as string[]).map((c) => ({ nCaseid: c, ...scope(CASE_SESSIONS_SCOPE_SQL, [c, nUserid]).data![0] })) };
    }
    if (text !== CASE_SESSIONS_SCOPE_SQL) return { success: false, error: 'unknown query' };
    const [nCaseid, nUserid] = params.map((p) => String(p).toLowerCase());
    const bMember = WORLD.team.some((t) => t.nUserid === nUserid && t.nCaseid === nCaseid && t.cStatus === 'A');
    const aAssigned = WORLD.assigned
      .filter((a) => a.nUserid === nUserid && !a.deleted && WORLD.sessions[a.nSesid]?.nCaseid === nCaseid && !WORLD.sessions[a.nSesid]?.deleted)
      .map((a) => a.nSesid);
    return { success: true, data: [{ bMember, aAssigned }] };
  }

  function build() {
    const db = {
      rowQuery: sessionRuleRowQuery(WORLD, scope),
      executeRef: jest.fn(async (_fn: string, _params: any) => ({ success: true, data: [SESSION_ROWS] })),
    };
    const svc: SessionService = new (SessionService as any)(db, {}, {}, {}, {}, {}, {}, { get: () => undefined }, {}, {}, {}, {});
    const sessions = new SessionController(svc, {} as any, {} as any);
    const transcriptSvc = { sessionCombo: jest.fn(async () => [{ nSesid: S1, cName: 'secret combo' }]) };
    const transcripts = new TranscriptController(transcriptSvc as any, {} as any, {} as any, { get: () => undefined } as any, {} as any, db as any);
    return { db, sessions, transcripts, transcriptSvc };
  }

  it('an inactive team member with no assignment lists nothing and no SP runs (all three routes); the rule asked is active-only', async () => {
    const { db, sessions, transcripts, transcriptSvc } = build();
    expect(await sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(INACTIVE)))).toEqual([]);
    expect(await transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(INACTIVE)))).toEqual([]);
    expect(await sessions.getSessionsByCaseIds({ nCaseids: [CASE, OTHER_CASE] } as any, req(user(INACTIVE)))).toEqual([]);
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(transcriptSvc.sessionCombo).not.toHaveBeenCalled();
    expect(db.rowQuery).toHaveBeenCalledTimes(3);
    for (const [text, params] of db.rowQuery.mock.calls) {
      expect(isActiveOnlyRule(text)).toBe(true);
      expect(params[1]).toBe(INACTIVE);
    }
  });

  it('an inactive team member WHO IS ASSIGNED to a session of the case is served (session list: only that session, N1)', async () => {
    const { db, sessions, transcripts, transcriptSvc } = build();
    expect(await sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(INACTIVE_ASSIGNED)))).toEqual([SESSION_ROWS[1]]);
    // Task 31 (N1 extended to session_combo and getSessionsByCaseIds): only the assigned session S2 is listed.
    expect(await transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(INACTIVE_ASSIGNED)))).toEqual([]);
    expect(await sessions.getSessionsByCaseIds({ nCaseids: [CASE, OTHER_CASE] } as any, req(user(INACTIVE_ASSIGNED)))).toEqual([SESSION_ROWS[1]]);
    expect(db.executeRef.mock.calls).toEqual([
      ['realtime_combo_sessionlist', { nCaseid: CASE }],
      ['realtime_combo_sessionlist_bycases', { nCaseids: [CASE] }],
    ]);
    expect(transcriptSvc.sessionCombo).toHaveBeenCalledTimes(1);
  });

  it('Task 30 fix round 2 (N1): session/getSessionsByCaseId lists only the assigned session to a caller with no active row; inactive = removed', async () => {
    const inactive = build();
    const removed = build();
    const a = await inactive.sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(INACTIVE_ASSIGNED)));
    const b = await removed.sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(REMOVED_ASSIGNED)));
    expect(a).toEqual([{ nSesid: S2, cName: 'secret 2', nCaseid: CASE }]);
    expect(b).toEqual(a);
    const active = build();
    expect(await active.sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(ACTIVE)))).toEqual(SESSION_ROWS);
  });

  it('Task 31 (N1 extended): transcript/session_combo and session/getSessionsByCaseIds list only the assigned sessions to a caller with no active row; members unchanged', async () => {
    for (const who of [INACTIVE_ASSIGNED, REMOVED_ASSIGNED]) {
      const b = build();
      b.transcriptSvc.sessionCombo.mockResolvedValue([{ nSesid: S1, cName: 'secret combo 1' }, { nSesid: S2, cName: 'combo 2' }]);
      expect(await b.transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(who)))).toEqual([{ nSesid: S2, cName: 'combo 2' }]);
      expect(await b.sessions.getSessionsByCaseIds({ nCaseids: [CASE, OTHER_CASE] } as any, req(user(who)))).toEqual([SESSION_ROWS[1]]);
    }
    const active = build();
    active.transcriptSvc.sessionCombo.mockResolvedValue([{ nSesid: S1, cName: 'a' }, { nSesid: S2, cName: 'b' }]);
    expect(await active.transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(ACTIVE)))).toHaveLength(2);
    expect(await active.sessions.getSessionsByCaseIds({ nCaseids: [CASE] } as any, req(user(ACTIVE)))).toEqual(SESSION_ROWS);
  });

  it('Task 31: a failed scope look-up lists nothing from session_combo or getSessionsByCaseIds to a caller with no active row', async () => {
    const { db, sessions, transcripts } = build();
    db.rowQuery.mockImplementation(async (text: string, params: any[]) =>
      (text === CASE_SESSIONS_SCOPE_SQL || text === CASES_SESSIONS_SCOPE_SQL) ? { success: false, error: 'down' } : sessionRuleRowQuery(WORLD)(text, params));
    expect(await transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(INACTIVE_ASSIGNED)))).toEqual([]);
    expect(await sessions.getSessionsByCaseIds({ nCaseids: [CASE] } as any, req(user(INACTIVE_ASSIGNED)))).toEqual([]);
  });

  it('Task 30 fix round 2 (N1): a failed scope look-up lists nothing to a caller with no active row', async () => {
    const { db, sessions } = build();
    db.rowQuery.mockImplementation(async (text: string, params: any[]) =>
      text === CASE_SESSIONS_SCOPE_SQL ? { success: false, error: 'down' } : sessionRuleRowQuery(WORLD)(text, params));
    expect(await sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(INACTIVE_ASSIGNED)))).toEqual([]);
  });

  it('an active member is served (only their case); a platform admin is served with no look-up', async () => {
    const active = build();
    expect(await active.sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(ACTIVE)))).toEqual(SESSION_ROWS);
    expect(await active.transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(ACTIVE)))).toHaveLength(1);
    await active.sessions.getSessionsByCaseIds({ nCaseids: [CASE, OTHER_CASE] } as any, req(user(ACTIVE)));
    expect(active.db.executeRef.mock.calls[1]).toEqual(['realtime_combo_sessionlist_bycases', { nCaseids: [CASE] }]);

    const admin = build();
    expect(await admin.sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(ADMIN, true)))).toEqual(SESSION_ROWS);
    expect(await admin.transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(ADMIN, true)))).toHaveLength(1);
    await admin.sessions.getSessionsByCaseIds({ nCaseids: [CASE, OTHER_CASE] } as any, req(user(ADMIN, true)));
    expect(admin.db.executeRef.mock.calls[1]).toEqual(['realtime_combo_sessionlist_bycases', { nCaseids: [CASE, OTHER_CASE] }]);
    expect(admin.db.rowQuery).not.toHaveBeenCalled();
  });

  it('an ended active member is refused as before (nothing listed, no SP)', async () => {
    const { db, sessions, transcripts, transcriptSvc } = build();
    expect(await sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(ENDED)))).toEqual([]);
    expect(await transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(ENDED)))).toEqual([]);
    expect(await sessions.getSessionsByCaseIds({ nCaseids: [CASE] } as any, req(user(ENDED)))).toEqual([]);
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(transcriptSvc.sessionCombo).not.toHaveBeenCalled();
  });
});

/** The five people every family is asked about, on S2 (a session of CASE; INACTIVE_ASSIGNED is assigned to it). */
const PEOPLE: Array<[string, any, boolean]> = [
  ['an inactive team member with no assignment: REFUSED (no data, no SP)', user(INACTIVE), false],
  ['an inactive team member assigned to the session: served as before', user(INACTIVE_ASSIGNED), true],
  ['an active member: served', user(ACTIVE), true],
  ['a platform admin: served', user(ADMIN, true), true],
  ['an ended active member: refused as before', user(ENDED), false],
];

describe('F1 socket join: join-room S<nSesid> and fetch-data on a verified user socket', () => {
  const quiet = jest.spyOn(console, 'log');
  beforeAll(() => quiet.mockImplementation(() => { }));
  afterAll(() => quiet.mockRestore());

  /** The Realtime card's live feed reads (realtime-feed-rule.ts): the session's case, then an active team row there. */
  function feedReads(text: string, params: any[]) {
    const lc = (v: unknown) => String(v).toLowerCase();
    if (text === FEED_SESSION_CASE_SQL) {
      const s = WORLD.sessions[lc(params[0])];
      return { success: true, data: s ? [{ nCaseid: s.nCaseid }] : [] };
    }
    if (text === ACTIVE_MEMBER_SQL) {
      return { success: true, data: [{ ok: WORLD.team.some((r) => lc(r.nCaseid) === lc(params[0]) && lc(r.nUserid) === lc(params[1]) && r.cStatus === 'A') }] };
    }
    return { success: false, error: 'unknown query' };
  }
  function gateway() {
    const deps = {
      streamData: { stopDemoStream: jest.fn(), streamData: jest.fn().mockResolvedValue(undefined), streamDataByPage: jest.fn(), streamDemoData: jest.fn() },
      savedata: { saveLostData: jest.fn().mockResolvedValue(undefined) },
      session: { joiningLog: jest.fn().mockResolvedValue({}), getSessiondata: jest.fn().mockResolvedValue([{ nSesid: S2 }]) },
      issue: { getAnnotationOfPages: jest.fn().mockResolvedValue([[], []]) },
      feed: { sanitizeLineCodes: jest.fn((c: any) => c), feedReceive: jest.fn(), refreshReceive: jest.fn(), checkSessionExists: jest.fn().mockReturnValue(true), streamSessionData: jest.fn() },
      // Realtime card: Open the live feed (RT, switch rule) is asked after the session rule; nobody here has it refused.
      db: { rowQuery: sessionRuleRowQuery(WORLD, feedReads), executeRef: jest.fn(async () => ({ success: true, data: [[{ jPermission: [], jEnforced: [] }]] })) },
    };
    const gw = new EventsGateway(
      deps.streamData as any, deps.savedata as any, deps.session as any, new UsersService(), deps.issue as any,
      {} as any, deps.feed as any, {} as any, deps.db as any,
    );
    gw.server = { to: jest.fn(() => ({ emit: jest.fn() })), in: jest.fn() } as any;
    (gw as any).logger = { log: jest.fn(), warn: jest.fn(), error: jest.fn(), fatal: jest.fn(), verbose: jest.fn() };
    return { gw, deps };
  }
  function socket(u: { userId: string; isAdmin: boolean }) {
    const rooms = new Set<string>(['sock-1']);
    return {
      id: 'sock-1', data: { kind: 'user', userId: u.userId, isAdmin: u.isAdmin }, rooms, handshake: { query: {}, auth: {}, headers: {} },
      join: jest.fn((room: string) => { rooms.add(room); }), leave: jest.fn(), emit: jest.fn(),
    } as any;
  }

  it.each(PEOPLE)('%s', async (_who, u, served) => {
    const { gw, deps } = gateway();
    const client = socket(u);
    await gw.handleJoinRoom({ room: `S${S2}`, nSesid: S2 }, client);
    expect(client.join.mock.calls).toEqual(served ? [[`S${S2}`]] : []);
    expect(deps.session.joiningLog).toHaveBeenCalledTimes(served ? 1 : 0);
    if (!served) {
      // fetch-data on the same session reads nothing either
      await gw.fetchData(client, { nSesid: S2, nCaseid: CASE });
      expect(deps.issue.getAnnotationOfPages).not.toHaveBeenCalled();
      expect(deps.streamData.streamData).not.toHaveBeenCalled();
    }
    // the socket rule is the active-only text; an admin is never looked up
    if (u.isAdmin) expect(deps.db.rowQuery).not.toHaveBeenCalled();
    for (const [text, params] of deps.db.rowQuery.mock.calls.filter(([t]) => t !== FEED_SESSION_CASE_SQL && t !== ACTIVE_MEMBER_SQL)) {
      expect(isActiveOnlyRule(text)).toBe(true);
      expect(params).toEqual([S2, u.userId]);
    }
  });

  it('the inactive member assigned to S2 still cannot join S1, a session of the same case they are not assigned to', async () => {
    const { gw } = gateway();
    const client = socket(user(INACTIVE_ASSIGNED));
    await gw.handleJoinRoom({ room: `S${S1}`, nSesid: S1 }, client);
    expect(client.join).not.toHaveBeenCalled();
  });
});

describe('F1 by-id open: every single-session HTTP check (callerCanSeeSession)', () => {
  const T = 'b1111111-1111-4111-8111-111111111111'; // a transcript published to S2
  /** Texts other than the session rule: the live test, the transcript's session, the quick-mark place, the export scope. */
  function other(text: string, params: any[]) {
    if (text === LIVE_SESSIONS_SQL) return { success: true, data: [{ nSesid: S2, bLive: false }] };
    if (text === TRANSCRIPT_SESSION_BY_ID_SQL) return { success: true, data: params[0] === T ? [{ nSesid: S2 }] : [] };
    if (text === QUICK_MARK_SESSION_SQL) return { success: true, data: params[0] === S2 && params[1] === CASE ? [{ '?column?': 1 }] : [] };
    if (text === EXPORT_FILE_SCOPE_SQL) return { success: true, data: params[0] === T ? [{ nSesid: S2, nCaseid: CASE }] : [] };
    // Task 23 fix round 1: the export download reads the caller's account first; every person here is an active account.
    if (text === EXPORT_CALLER_ACCOUNT_SQL) return { success: true, data: [{ bActive: true, bAdmin: params[0] === ADMIN }] };
    return { success: false, error: 'unknown query' };
  }
  const SECRET = { msg: 1, secret: 'testimony' };

  function build() {
    const db = { rowQuery: sessionRuleRowQuery(WORLD, other), executeRef: jest.fn(async () => ({ success: true, data: [[]] })) };
    const svc: SessionService = new (SessionService as any)(db, {}, {}, {}, {}, {}, {}, { get: () => undefined }, {}, {}, {}, {});
    const read = jest.spyOn(svc, 'getRealtimeSessionData').mockResolvedValue(SECRET as any);
    const log = jest.spyOn(svc, 'joiningLog').mockResolvedValue({ msg: 1 } as any);
    const sessions = new SessionController(svc, {} as any, {} as any);
    const feed = { getTotalPages: jest.fn(async () => ({ msg: 1, total: 7 })), getFeedData: jest.fn(async () => SECRET) };
    const feeds = new FeedController(feed as any, {} as any, db as any);
    const tsvc = { gettranscriptDetail: jest.fn(async () => SECRET) };
    const transcripts = new TranscriptController(tsvc as any, {} as any, {} as any, { get: () => undefined } as any, {} as any, db as any);
    const gate = { check: jest.fn(async () => { throw new Error('reached the access limit'); }) };
    return { db, read, log, sessions, feed, feeds, tsvc, transcripts, gate };
  }

  // Task 30 fix round 2 (realtimedatabysesid ruling): served only for the caller's assigned session. The gate asks
  // SESSION_ACCESS_SQL for the REQUESTED nSesid, so an inactive or removed person assigned to S2 is refused S1.
  it.each([['inactive + assigned to S2', INACTIVE_ASSIGNED], ['removed + assigned to S2', REMOVED_ASSIGNED]])(
    'GET session/realtimedatabysesid: %s gets S2 and is refused S1 of the same case', async (_who, id) => {
      const { read, sessions } = build();
      expect(await sessions.getRealtimeSessionData({ nSesid: S2 } as any, req(user(id)))).toEqual(SECRET);
      expect(await sessions.getRealtimeSessionData({ nSesid: S1 } as any, req(user(id)))).toEqual({ msg: -1 });
      expect(read).toHaveBeenCalledTimes(1);
      expect(read).toHaveBeenCalledWith(expect.objectContaining({ nSesid: S2 }));
    });

  describe.each(PEOPLE)('%s', (_who, u, served) => {
    it('GET session/realtimedatabysesid (the transcript of a session by id)', async () => {
      const { read, sessions } = build();
      const res = await sessions.getRealtimeSessionData({ nSesid: S2 } as any, req(u));
      expect(res).toEqual(served ? SECRET : { msg: -1 });
      expect(read).toHaveBeenCalledTimes(served ? 1 : 0);
    });

    it('GET feed/pages/total and feed/pages/data', async () => {
      const { feed, feeds } = build();
      expect(await feeds.getTotalPages({ nSesid: S2 } as any, req(u))).toEqual(served ? { msg: 1, total: 7 } : { msg: -1, total: 0 });
      if (served) expect(await feeds.getList({ nSesid: S2, pages: [1] } as any, req(u))).toEqual(SECRET);
      else await expect(feeds.getList({ nSesid: S2, pages: [1] } as any, req(u))).rejects.toBeInstanceOf(NotFoundException);
      expect(feed.getTotalPages).toHaveBeenCalledTimes(served ? 1 : 0);
      expect(feed.getFeedData).toHaveBeenCalledTimes(served ? 1 : 0);
    });

    it('POST session/log/join writes the caller\'s join row only when served', async () => {
      const { log, sessions } = build();
      const res = await sessions.joiningLog({ nSesid: S2, cStatus: 'J' } as any, req(u));
      expect(log).toHaveBeenCalledTimes(served ? 1 : 0);
      if (!served) expect(res).toMatchObject({ msg: -1 });
    });

    it('GET transcript/get_transcript_detail (a transcript published to the session)', async () => {
      const { tsvc, transcripts } = build();
      const res = await transcripts.gettranscriptDetail({ cTransid: T } as any, req(u));
      expect(tsvc.gettranscriptDetail).toHaveBeenCalledTimes(served ? 1 : 0);
      if (served) expect(res).toEqual(SECRET);
    });

    it('Quick Mark add (fact/insertHighlights, issue/insertHighlights): the session must be visible', async () => {
      const { db } = build();
      const add = assertCanAddQuickMark(db as any, u, { nCaseid: CASE, nSessionid: S2 } as any);
      if (served) await expect(add).resolves.toBeUndefined();
      else await expect(add).rejects.toBeInstanceOf(ForbiddenException);
    });

    it('GET transcript/exportfile (Task 23): inherits the rule through callerCanSeeSession', async () => {
      const { db, gate } = build();
      const run = assertCallerCanDownloadExport(db as any, gate as any, u, { cTransid: T, owner: u.userId } as any, () => true);
      if (!served) {
        await expect(run).rejects.toBeInstanceOf(ForbiddenException);
        expect(gate.check).not.toHaveBeenCalled(); // refused at the session rule, before the access limit and the ED read
        expect(db.executeRef).not.toHaveBeenCalled();
      } else if (u.isAdmin) {
        await expect(run).resolves.toBeUndefined();
      } else {
        await run.catch(() => undefined);
        expect(gate.check).toHaveBeenCalled(); // past the session rule, on to the access limit
      }
    });
  });

  it('browser requests ask the active-only text; since fix round 3 (F2) an edge-token request (a venue box room sign-in) asks the same', async () => {
    const browser = build();
    expect(await callerCanSeeSession(browser.db as any, user(INACTIVE) as any, S2)).toBe(false);
    expect(isActiveOnlyRule(browser.db.rowQuery.mock.calls[0][0])).toBe(true);

    // Task 20 fix round 3, F2 (owner 2026-12-05: "A valid token does not override revoked access"): the same inactive
    // person through a box's edge token is refused now (fix round 2 kept the any-status rule for this caller). The user
    // the middleware builds for an edge token is { userId, isAdmin: false }, as for a cookie JWT; the request also
    // carries req.edge. The edge-token authenticator refuses this person first (realtime-edge-token.standing.spec.ts);
    // this proves the session rule behind it agrees.
    const edge = build();
    const viaBox = { userId: INACTIVE, isAdmin: false } as any;
    expect(await callerCanSeeSession(edge.db as any, viaBox, S2)).toBe(false);
    expect(isActiveOnlyRule(edge.db.rowQuery.mock.calls[0][0])).toBe(true);
    const res = await edge.sessions.getRealtimeSessionData({ nSesid: S2 } as any, { user: viaBox, edge: { nEdgeid: 'box' } } as any);
    expect(res).toEqual({ msg: -1 });
    expect(edge.read).not.toHaveBeenCalled();
    // through a box: an active member and the person assigned to the session are served; an ended member and a
    // stranger are refused, as before
    const served = build();
    const active = { userId: ACTIVE, isAdmin: false } as any;
    const assignee = { userId: INACTIVE_ASSIGNED, isAdmin: false } as any;
    expect(await served.sessions.getRealtimeSessionData({ nSesid: S2 } as any, { user: active, edge: { nEdgeid: 'box' } } as any)).toEqual(SECRET);
    expect(await served.sessions.getRealtimeSessionData({ nSesid: S2 } as any, { user: assignee, edge: { nEdgeid: 'box' } } as any)).toEqual(SECRET);
    expect(await callerCanSeeSession(edge.db as any, { userId: ENDED, isAdmin: false } as any, S2)).toBe(false);
    expect(await callerCanSeeSession(edge.db as any, { userId: 'a9999999-9999-4999-8999-999999999999', isAdmin: false } as any, S2)).toBe(false);
  });
});

describe('F1 transcript lists and paths: transcript/get_transcripts and the file reads by source path (visibleSessionIds)', () => {
  const T1 = 'b1111111-1111-4111-8111-111111111111'; // published to S1
  const T2 = 'b1111111-1111-4111-8111-111111111112'; // published to S2
  const T_OTHER = 'b2222222-2222-4222-8222-222222222222'; // published to S_OTHER
  const LIST = [
    { cTransid: T1, cTitle: 'secret 1', nSesid: S1, cPath: 'source_1.json' },
    { cTransid: T2, cTitle: 'secret 2', nSesid: S2, cPath: 'source_2.json' },
    { cTransid: T_OTHER, cTitle: 'secret other', nSesid: S_OTHER, cPath: 'source_other.json' },
  ];
  const SECRET = { msg: 1, secret: 'testimony' };
  /** transcript."Transcripts" by source path (TRANSCRIPT_SESSIONS_BY_PATH_SQL). */
  function other(text: string, params: any[]) {
    if (text === TRANSCRIPT_SESSIONS_BY_PATH_SQL) return { success: true, data: LIST.filter((t) => t.cPath === params[0]).map((t) => ({ nSesid: t.nSesid })) };
    return { success: false, error: 'unknown query' };
  }
  function build() {
    const db = { rowQuery: sessionRuleRowQuery(WORLD, other) };
    const tsvc = {
      getTranscripts: jest.fn(async () => LIST),
      getTranscriptFiledata: jest.fn(async () => SECRET),
      getTranscriptSummary: jest.fn(async () => SECRET),
    };
    const transcripts = new TranscriptController(tsvc as any, {} as any, {} as any, { get: () => undefined } as any, {} as any, db as any);
    return { db, tsvc, transcripts };
  }
  let quiet: jest.SpyInstance;
  beforeAll(() => { quiet = jest.spyOn(console, 'log').mockImplementation(() => { }); }); // the controller logs each query
  afterAll(() => quiet.mockRestore());

  /** The transcripts each person may list, and so the source files each may read. */
  const LISTED: Array<[string, any, string[]]> = [
    ['an inactive team member with no assignment: lists none, reads none', user(INACTIVE), []],
    ['an inactive team member assigned to S2: only the transcript of S2, as before', user(INACTIVE_ASSIGNED), [T2]],
    ['an active member: the transcripts of their case', user(ACTIVE), [T1, T2]],
    ['a platform admin: every transcript, no look-up', user(ADMIN, true), [T1, T2, T_OTHER]],
    ['an ended active member: none, as before', user(ENDED), []],
  ];

  it.each(LISTED)('%s', async (_who, u, visible) => {
    const { db, tsvc, transcripts } = build();
    const listed: any = await transcripts.gettranscripts({} as any, req(u));
    expect(listed.map((t: any) => t.cTransid)).toEqual(visible);

    for (const t of LIST) {
      const read = visible.includes(t.cTransid);
      await expect(callerCanReadTranscriptFile(db as any, u, t.cPath)).resolves.toBe(read);
      tsvc.getTranscriptFiledata.mockClear();
      tsvc.getTranscriptSummary.mockClear();
      const data = await transcripts.getTranscriptFiledata({ cPath: t.cPath } as any, req(u));
      const summary = await transcripts.getTranscriptSummary({ cPath: t.cPath } as any, req(u));
      expect(tsvc.getTranscriptFiledata).toHaveBeenCalledTimes(read ? 1 : 0);
      expect(tsvc.getTranscriptSummary).toHaveBeenCalledTimes(read ? 1 : 0);
      if (read) expect([data, summary]).toEqual([SECRET, SECRET]);
    }

    // every session rule asked is the active-only text; an admin asks none
    const asked = db.rowQuery.mock.calls.filter(([text]) => text !== TRANSCRIPT_SESSIONS_BY_PATH_SQL);
    if (u.isAdmin) expect(db.rowQuery).not.toHaveBeenCalled();
    else expect(asked.length).toBeGreaterThan(0);
    for (const [text, params] of asked) {
      expect(isActiveOnlyRule(text)).toBe(true);
      expect(params[1]).toBe(u.userId);
    }
  });
});

describe('Task 30 fix round 1 (Minor M1): an assignment the session editor removed ("dDelDt" set) opens nothing', () => {
  const TAKEN_OFF = '66666666-6666-4666-8666-666666666666'; // CASE row 'I', assignment to S2 deleted
  const REMOVED_TAKEN_OFF = '77777777-7777-4777-8777-777777777777'; // no team row, assignment to S2 deleted
  const M1_WORLD: SessionRuleWorld = {
    ...WORLD,
    team: [...WORLD.team, { nUserid: TAKEN_OFF, nCaseid: CASE, cStatus: 'I' }],
    assigned: [...WORLD.assigned, { nUserid: TAKEN_OFF, nSesid: S2, deleted: true }, { nUserid: REMOVED_TAKEN_OFF, nSesid: S2, deleted: true }],
  };
  const db = { rowQuery: sessionRuleRowQuery(M1_WORLD) };

  it('inactive or removed, with only a deleted assignment: the session is not visible', async () => {
    expect(await callerCanSeeSession(db as any, user(TAKEN_OFF) as any, S2)).toBe(false);
    expect(await callerCanSeeSession(db as any, user(REMOVED_TAKEN_OFF) as any, S2)).toBe(false);
  });

  it('a live assignment still opens the session (unchanged)', async () => {
    expect(await callerCanSeeSession(db as any, user(INACTIVE_ASSIGNED) as any, S2)).toBe(true);
    expect(await callerCanSeeSession(db as any, user(ACTIVE) as any, S2)).toBe(true);
  });
});

describe('Task 31 fix round 2 (I3, owner 2026-12-06 "Add a marker"): a row an issue path wrote is not an assignment', () => {
  const ISSUE_ONLY_REMOVED = '99999999-9999-4999-8999-999999999991'; // no team row; only a setdefault row on S2 ("bAssigned" false)
  const ISSUE_ONLY_INACTIVE = '99999999-9999-4999-8999-999999999992'; // CASE row 'I'; only a setdefault row on S2
  const I3_WORLD: SessionRuleWorld = {
    ...WORLD,
    team: [...WORLD.team, { nUserid: ISSUE_ONLY_INACTIVE, nCaseid: CASE, cStatus: 'I' }],
    assigned: [...WORLD.assigned,
      { nUserid: ISSUE_ONLY_REMOVED, nSesid: S2, preference: true },
      { nUserid: ISSUE_ONLY_INACTIVE, nSesid: S2, preference: true }],
  };
  const db = { rowQuery: sessionRuleRowQuery(I3_WORLD) };

  it('a removed or inactive member whose only row came from issue/setdefault cannot open the session', async () => {
    expect(await callerCanSeeSession(db as any, user(ISSUE_ONLY_REMOVED) as any, S2)).toBe(false);
    expect(await callerCanSeeSession(db as any, user(ISSUE_ONLY_INACTIVE) as any, S2)).toBe(false);
  });

  it('nor is the case listed to them by its session audience', () => {
    expect(answerSessionRule(I3_WORLD, CASE_SESSIONS_AUDIENCE_SQL, [CASE, ISSUE_ONLY_REMOVED])?.data).toEqual([]);
  });

  it('a real assignee (marker set) is still served; an active member too', async () => {
    expect(await callerCanSeeSession(db as any, user(INACTIVE_ASSIGNED) as any, S2)).toBe(true);
    expect(await callerCanSeeSession(db as any, user(REMOVED_ASSIGNED) as any, S2)).toBe(true);
    expect(await callerCanSeeSession(db as any, user(ACTIVE) as any, S2)).toBe(true);
  });

  it('the check itself: a text without the marker test lets the issue-only row through (what the fix closes)', () => {
    const noMarker = CASE_SESSIONS_AUDIENCE_SQL.replace(/ AND d\."bAssigned" IS TRUE/g, '');
    expect(noMarker).not.toContain('"bAssigned"');
    expect(answerSessionRule(I3_WORLD, noMarker, [CASE, ISSUE_ONLY_REMOVED])?.data.length).toBe(1);
  });
});
