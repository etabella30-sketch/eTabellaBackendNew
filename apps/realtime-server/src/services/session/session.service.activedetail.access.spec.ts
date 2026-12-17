import { SESSION_ACCESS_SQL } from '../../events/realtime-socket-access';
import { SessionController } from '../../controllers/session/session.controller';
import { isActiveOnlyRule, sessionRuleRowQuery, SessionRuleWorld } from './session-rule-world-spec';
import { SessionService } from './session.service';

/*
 * Task 20 fix round 3, F3 (owner decision 2026-12-05, binding: "Implement consistent session authorisation"):
 * GET session/activesession/detail (realtime.et_realtime_sessiondata by nSesid, plus the page count) had no session
 * check, and it is on the venue box's relay list (`session.detail`). It now runs the by-id session-open rule first,
 * callerCanSeeSession over SESSION_ACCESS_SQL: a platform admin, a person assigned to the session, or an ACTIVE team
 * member of its case, none past the access limit; deleted sessions, a non-UUID id and a failed look-up refused. The
 * token user (req.user) is asked, never a client-sent id. A refusal is the route's existing failure body
 * { msg: -1, value: 'Failed to fetch' } and the SP never runs. The access limit is also the interceptor's (nSesid,
 * coverage `resolved`). A request a venue box relays with a person's edge token gets the same rule here (its user is
 * { userId, isAdmin: false }) after the edge-token authenticator's own per-request checks (F2,
 * realtime-edge-token.standing.spec.ts covers this route there). Device / service credentials have no path here: this
 * route sits behind RealtimeAuthMiddleware only, so without a person req.user is absent and nothing is read.
 */

const CASE = 'c1111111-1111-4111-8111-111111111111';
const S1 = 'a1111111-1111-4111-8111-111111111111'; // a session of CASE
const S2 = 'a1111111-1111-4111-8111-111111111112'; // another session of CASE
const S_DELETED = 'a1111111-1111-4111-8111-111111111113'; // a deleted session of CASE

const ACTIVE = '11111111-1111-4111-8111-111111111111'; // CASE row 'A'
const INACTIVE = '22222222-2222-4222-8222-222222222222'; // CASE row 'I', no assignment
const INACTIVE_ASSIGNED = '33333333-3333-4333-8333-333333333333'; // CASE row 'I', assigned to S2
const ASSIGNEE = '44444444-4444-4444-8444-444444444444'; // no team row, assigned to S1
const ENDED = '55555555-5555-4555-8555-555555555555'; // CASE row 'A', access ended
const ADMIN = '66666666-6666-4666-8666-666666666666'; // platform admin, on no team
const STRANGER = '77777777-7777-4777-8777-777777777777'; // no row, no assignment

const WORLD: SessionRuleWorld = {
  sessions: { [S1]: { nCaseid: CASE }, [S2]: { nCaseid: CASE }, [S_DELETED]: { nCaseid: CASE, deleted: true } },
  team: [
    { nUserid: ACTIVE, nCaseid: CASE, cStatus: 'A' },
    { nUserid: INACTIVE, nCaseid: CASE, cStatus: 'I' },
    { nUserid: INACTIVE_ASSIGNED, nCaseid: CASE, cStatus: 'I' },
    { nUserid: ENDED, nCaseid: CASE, cStatus: 'A' },
  ],
  assigned: [{ nUserid: INACTIVE_ASSIGNED, nSesid: S2 }, { nUserid: ASSIGNEE, nSesid: S1 }],
  ended: [{ nUserid: ENDED, nCaseid: CASE }],
};

const SP_ROW = { nSesid: S1, cName: 'Day 1', nLines: 25, isTrans: false };
const FAILED = { msg: -1, value: 'Failed to fetch' };

function build(rowQuery = sessionRuleRowQuery(WORLD)) {
  const db = {
    rowQuery,
    executeRef: jest.fn(async (_fn: string, query: any) => ({ success: true, data: [[{ ...SP_ROW, nSesid: query.nSesid }]] })),
  };
  const svc: SessionService = new (SessionService as any)(db, {}, {}, {}, {}, {}, {}, { get: () => undefined }, {}, {}, {}, {});
  const files = jest.spyOn(svc, 'getFilesCount').mockResolvedValue({ maxNumber: 7, pageRes: [{ page: 1 }] } as any);
  const ctrl = new SessionController(svc, {} as any, {} as any);
  return { db, svc, files, ctrl };
}

const user = (userId: string, isAdmin = false) => ({ userId, isAdmin });
const req = (u: any, extra: Record<string, any> = {}) => ({ user: u, ...extra }) as any;
const query = (nSesid: string, nUserid?: string) => ({ nSesid, nUserid }) as any;

describe('GET session/activesession/detail: the by-id session rule before et_realtime_sessiondata (F3)', () => {
  afterEach(() => jest.restoreAllMocks());

  it.each([
    ['a stranger (no team row, no assignment)', user(STRANGER), S1],
    ['an inactive team member with no assignment', user(INACTIVE), S1],
    ['an inactive team member assigned to ANOTHER session of the case', user(INACTIVE_ASSIGNED), S1],
    ['an active member whose access to the case has ended', user(ENDED), S1],
    ['an active member, for a deleted session', user(ACTIVE), S_DELETED],
  ])('%s: refused with the failure body, the SP never runs', async (_who, u, nSesid) => {
    const { db, files, ctrl } = build();
    await expect(ctrl.getActiveSessionDetail(query(nSesid, u.userId), req(u))).resolves.toEqual(FAILED);
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(files).not.toHaveBeenCalled();
    // the rule asked is the active-only session text, with the session and the token user
    expect(db.rowQuery.mock.calls).toEqual([[SESSION_ACCESS_SQL, [nSesid, u.userId]]]);
    expect(isActiveOnlyRule(db.rowQuery.mock.calls[0][0])).toBe(true);
  });

  it.each([
    ['an active member', user(ACTIVE), S1],
    ['an inactive team member assigned to the session', user(INACTIVE_ASSIGNED), S2],
    ['a person assigned to the session with no team row', user(ASSIGNEE), S1],
  ])('%s: served the same row as before (SP row + page count)', async (_who, u, nSesid) => {
    const { db, ctrl } = build();
    await expect(ctrl.getActiveSessionDetail(query(nSesid, u.userId), req(u))).resolves.toEqual({ ...SP_ROW, nSesid, maxNumber: 7, pageRes: [{ page: 1 }] });
    expect(db.executeRef.mock.calls).toEqual([['realtime_sessiondata', { nSesid, nUserid: u.userId }, 'realtime']]);
  });

  it('a platform admin: served with no membership look-up', async () => {
    const { db, ctrl } = build();
    await expect(ctrl.getActiveSessionDetail(query(S1, ADMIN), req(user(ADMIN, true)))).resolves.toMatchObject({ nSesid: S1, maxNumber: 7 });
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).toHaveBeenCalledTimes(1);
  });

  it('the token user is asked, never the nUserid the request carries', async () => {
    const { db, ctrl } = build();
    await expect(ctrl.getActiveSessionDetail(query(S1, ACTIVE), req(user(INACTIVE)))).resolves.toEqual(FAILED);
    expect(db.rowQuery.mock.calls[0][1]).toEqual([S1, INACTIVE]);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a membership look-up that fails, or throws, refuses (no SP); no user, or a non-UUID id, refuses without a look-up', async () => {
    for (const rowQuery of [jest.fn(async () => ({ success: false, error: 'db down' })), jest.fn(async () => { throw new Error('connection reset'); })]) {
      const { db, ctrl } = build(rowQuery as any);
      await expect(ctrl.getActiveSessionDetail(query(S1, ACTIVE), req(user(ACTIVE)))).resolves.toEqual(FAILED);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
    const { db, ctrl } = build();
    await expect(ctrl.getActiveSessionDetail(query(S1), req(undefined))).resolves.toEqual(FAILED);
    await expect(ctrl.getActiveSessionDetail(query('not-a-session', ACTIVE), req(user(ACTIVE)))).resolves.toEqual(FAILED);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a request a venue box relays with a person\'s edge token follows the same rule (F2): inactive refused, active member and assignee served', async () => {
    const viaBox = (userId: string) => req(user(userId), { edge: { nEdgeid: 'box', jti: 'j', cases: [CASE] } });
    const { db, ctrl } = build();
    await expect(ctrl.getActiveSessionDetail(query(S1, INACTIVE), viaBox(INACTIVE))).resolves.toEqual(FAILED);
    expect(db.executeRef).not.toHaveBeenCalled();
    await expect(ctrl.getActiveSessionDetail(query(S1, ACTIVE), viaBox(ACTIVE))).resolves.toMatchObject({ nSesid: S1, maxNumber: 7 });
    await expect(ctrl.getActiveSessionDetail(query(S2, INACTIVE_ASSIGNED), viaBox(INACTIVE_ASSIGNED))).resolves.toMatchObject({ nSesid: S2, maxNumber: 7 });
    for (const [text] of db.rowQuery.mock.calls) expect(isActiveOnlyRule(text)).toBe(true);
  });

  it('a failed SP answers its failure body without the database\'s words (Realtime card R2)', async () => {
    const { db, ctrl } = build();
    db.executeRef.mockResolvedValueOnce({ success: false, error: 'sp failed' } as any);
    await expect(ctrl.getActiveSessionDetail(query(S1, ACTIVE), req(user(ACTIVE)))).resolves.toEqual(FAILED);
  });
});
