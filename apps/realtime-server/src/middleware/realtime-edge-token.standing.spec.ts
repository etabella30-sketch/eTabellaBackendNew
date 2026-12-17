import { Logger } from '@nestjs/common';
import { randomUUID } from 'crypto';
import { importJWK, JWK, SignJWT } from 'jose';
import { CASES_LIST_AUDIENCE_LIMIT_OFF_SQL, CASES_LIST_AUDIENCE_SQL } from '@app/permissions';
import { EDGE_TOKEN_ISSUER, EDGE_TOKEN_TYP, edgeAudience, edgeRoomTokenClaims, generateEdgeSigningKey, signEdgeBoxToken } from '@app/edge-token';

import { sessionRuleRowQuery, SessionRuleWorld } from '../services/session/session-rule-world-spec';
import { RealtimeAuthMiddleware } from './realtime-auth.middleware';
import {
  EDGE_BOX_CASES_SQL,
  EDGE_SCOPE_ENTITY_SQL,
  EDGE_SCOPE_SESSIONS_SQL,
  EDGE_USER_ACTIVE_SQL,
  EdgeTokenAuthenticator,
} from './realtime-edge-token';

/*
 * Task 20 fix round 3, F2 (owner 2026-12-05, binding): "A valid token does not override revoked access. Authorisation
 * must reflect the user's current effective permissions." A venue box's online edge token is PERSON-BOUND (`sub`, the
 * room sign-in authapi issued to one person). Every request that carries one checks, at that moment:
 *  - the account (UserMaster active, read on every request, no cache),
 *  - effective membership of EVERY case the request reaches: an ACTIVE team row or a session assignment in the case,
 *    neither past the access limit (@app/permissions CASES_LIST_AUDIENCE_SQL, the session lists' rule),
 * on top of the token's own checks (signature, expiry, revocation, the token's cases, the box's assignment). The
 * database is a stand-in (session-rule-world-spec.ts) that answers the membership rule from the world below, which a
 * test may change between two requests carrying the SAME token. The table is the owner's, one test per row.
 * Device / service credentials (the box's device key, the service key) never reach this authenticator: they are
 * checked by edge/edge-auth.middleware.ts and RealtimeServiceOrAdminMiddleware and are untouched by F2.
 * Fix round 3b (M1, coordinator ruling): the ENDED test (dAccessEnd) follows CASE_ACCESS_ENFORCE like the rest of the
 * access limit. The owner table runs with the switch on; the switch-off rows are in the M1 describe; the session routes
 * describe runs with the switch off (the production default): the account and the active row / assignment still decide.
 */

const BOX = 'b0c5b0c5-0000-4000-8000-0000000000b1';
const CASE = 'c1111111-1111-4111-8111-111111111111';
const OTHER_CASE = 'c2222222-2222-4222-8222-222222222222';
const S1 = 'a1111111-1111-4111-8111-111111111111'; // a session of CASE
const S2 = 'a1111111-1111-4111-8111-111111111112'; // another session of CASE
const S_OTHER = 'a2222222-2222-4222-8222-222222222222'; // a session of OTHER_CASE
const FACT = 'fac70000-0000-4000-8000-0000000000f1'; // a FACT of CASE

const ACTIVE = '11111111-1111-4111-8111-111111111111'; // CASE row 'A' (the box operator in the operator test)
const INACTIVE = '22222222-2222-4222-8222-222222222222'; // CASE row 'I', no assignment
const INACTIVE_ASSIGNED = '33333333-3333-4333-8333-333333333333'; // CASE row 'I', assigned to S2
const ASSIGNEE = '44444444-4444-4444-8444-444444444444'; // no team row, assigned to S1
const ENDED = '55555555-5555-4555-8555-555555555555'; // CASE row 'A', access ended
const DISABLED = '66666666-6666-4666-8666-666666666666'; // CASE row 'A', account switched off
const NOW_MS = Date.UTC(2026, 11, 5, 10, 0, 0);
const NOW = Math.floor(NOW_MS / 1000);

interface World extends SessionRuleWorld {
  team: Array<{ nUserid: string; nCaseid: string; cStatus: string }>;
  /** UserMaster.cStatus = 'A' per user */
  accounts: Record<string, boolean>;
}

function world(): World {
  return {
    sessions: { [S1]: { nCaseid: CASE }, [S2]: { nCaseid: CASE }, [S_OTHER]: { nCaseid: OTHER_CASE } },
    team: [
      { nUserid: ACTIVE, nCaseid: CASE, cStatus: 'A' },
      { nUserid: INACTIVE, nCaseid: CASE, cStatus: 'I' },
      { nUserid: INACTIVE_ASSIGNED, nCaseid: CASE, cStatus: 'I' },
      { nUserid: ENDED, nCaseid: CASE, cStatus: 'A' },
      { nUserid: DISABLED, nCaseid: CASE, cStatus: 'A' },
    ],
    assigned: [{ nUserid: INACTIVE_ASSIGNED, nSesid: S2 }, { nUserid: ASSIGNEE, nSesid: S1 }],
    ended: [{ nUserid: ENDED, nCaseid: CASE }],
    accounts: { [ACTIVE]: true, [INACTIVE]: true, [INACTIVE_ASSIGNED]: true, [ASSIGNEE]: true, [ENDED]: true, [DISABLED]: false },
  };
}

/** The texts the authenticator asks besides the membership rule: the account, the scope reads, the box's cases. */
function otherTexts(w: World) {
  return (text: string, params: any[]) => {
    if (text === EDGE_USER_ACTIVE_SQL) {
      const active = w.accounts[params[0]];
      return { success: true, data: active === undefined ? [] : [{ bActive: active }] };
    }
    if (text === EDGE_SCOPE_SESSIONS_SQL) {
      return { success: true, data: params[0].filter((id: string) => w.sessions[id]).map((id: string) => ({ nSesid: id, nCaseid: w.sessions[id].nCaseid })) };
    }
    if (text === EDGE_SCOPE_ENTITY_SQL.fact) return { success: true, data: params[0].includes(FACT) ? [{ nCaseid: CASE }] : [] };
    if (text === EDGE_BOX_CASES_SQL) {
      return { success: true, data: params[0] === BOX ? params[1].filter((c: string) => [CASE, OTHER_CASE].includes(c)).map((c: string) => ({ nCaseid: c })) : [] };
    }
    if (Object.values(EDGE_SCOPE_ENTITY_SQL).includes(text)) return { success: true, data: [] };
    return { success: false, error: `unexpected query ${text}` };
  };
}

let signingKey: JWK;
let jwks: string;
beforeAll(async () => {
  signingKey = await generateEdgeSigningKey('kid-f2');
  const { d: _d, ...pub } = signingKey as any;
  jwks = JSON.stringify({ keys: [pub] });
});
beforeEach(() => {
  jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
});
const SAVED_SWITCH = process.env.CASE_ACCESS_ENFORCE;
afterEach(() => {
  if (SAVED_SWITCH === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = SAVED_SWITCH;
  jest.restoreAllMocks();
});
/** The access-limit switch, as the interceptor reads it (exactly 'true' is on). */
const setSwitch = (on: boolean) => { if (on) process.env.CASE_ACCESS_ENFORCE = 'true'; else delete process.env.CASE_ACCESS_ENFORCE; };

/** An online edge token as authapi signs it for `who`, valid for both cases (minted while `who` was entitled to them). */
async function tokenFor(who: string, claims: Record<string, any> = {}): Promise<string> {
  return new SignJWT({
    iss: EDGE_TOKEN_ISSUER, sub: who, userId: who, aud: edgeAudience(BOX), edge: BOX, cases: [CASE, OTHER_CASE], scope: 'rt',
    jti: randomUUID(), iat: NOW - 60, exp: NOW + 3600, auth_time: NOW - 120, ...claims,
  }).setProtectedHeader({ alg: 'ES256', typ: EDGE_TOKEN_TYP, kid: 'kid-f2' }).sign(await importJWK(signingKey, 'ES256'));
}

function build(w: World = world()) {
  const db = { rowQuery: sessionRuleRowQuery(w, otherTexts(w)), executeRef: jest.fn() };
  const redis = { keyExists: jest.fn(async () => 0), getValue: jest.fn(), deleteValue: jest.fn() };
  const env: Record<string, string> = { EDGE_ENABLED: '1', EDGE_TOKEN_JWKS: jwks };
  const auth = new EdgeTokenAuthenticator({ config: { get: (k: string) => env[k] }, redis, db, now: () => NOW_MS });
  return { w, db, redis, auth };
}

const req = (method: string, url: string, fields: Record<string, any>) =>
  ({ method, originalUrl: url, url, query: method === 'GET' ? fields : {}, body: method === 'GET' ? undefined : fields }) as any;
const realtimeData = (nSesid: string) => req('GET', `/session/realtimedatabysesid?nSesid=${nSesid}`, { nSesid });

const ALLOWED = { ok: true };
const NOT_MEMBER = { ok: false, status: 403, cCode: 'case_not_allowed' };
const INACTIVE_ACCOUNT = { ok: false, status: 401, cCode: 'user_inactive' };

describe('F2 owner table: a person-bound venue-box token follows the person\'s CURRENT permissions', () => {
  // With the access limit on (CASE_ACCESS_ENFORCE=true): the ended rows need it (fix round 3b, M1).
  beforeEach(() => setSwitch(true));

  it('active member + valid token: allowed; the membership rule asked is the session lists\' rule with the token user', async () => {
    const { db, auth } = build();
    const token = await tokenFor(ACTIVE);
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject({ ...ALLOWED, userId: ACTIVE, edge: { cases: [CASE] } });
    expect(db.rowQuery).toHaveBeenCalledWith(CASES_LIST_AUDIENCE_SQL, [[CASE], ACTIVE]);
    expect(db.rowQuery).toHaveBeenCalledWith(EDGE_USER_ACTIVE_SQL, [ACTIVE]);
  });

  it('inactive member + earlier-issued token: denied (403 case_not_allowed), though the token itself is still valid', async () => {
    const { auth } = build();
    await expect(auth.authenticate(realtimeData(S1), await tokenFor(INACTIVE))).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(realtimeData(S2), await tokenFor(INACTIVE))).resolves.toMatchObject(NOT_MEMBER);
  });

  it('member switched off, then on again, with the SAME token: denied, then allowed (no answer is kept between requests)', async () => {
    const { w, auth } = build();
    const token = await tokenFor(ACTIVE);
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject(ALLOWED);
    w.team.find((r) => r.nUserid === ACTIVE)!.cStatus = 'I';
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject(NOT_MEMBER);
    w.team.find((r) => r.nUserid === ACTIVE)!.cStatus = 'A';
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject(ALLOWED);
  });

  it('expired token: denied (401 token_expired), even for an active member', async () => {
    const { auth } = build();
    const expired = await tokenFor(ACTIVE, { iat: NOW - 7200, exp: NOW - 1, auth_time: NOW - 7300 });
    await expect(auth.authenticate(realtimeData(S1), expired)).resolves.toMatchObject({ ok: false, status: 401, cCode: 'token_expired' });
  });

  it('disabled account: denied (401 user_inactive) at once, before any case is looked at; re-enabled: allowed, same token', async () => {
    const { w, db, auth } = build();
    const token = await tokenFor(DISABLED);
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject(INACTIVE_ACCOUNT);
    expect(db.rowQuery).not.toHaveBeenCalledWith(CASES_LIST_AUDIENCE_SQL, expect.anything());
    expect(db.rowQuery).not.toHaveBeenCalledWith(EDGE_BOX_CASES_SQL, expect.anything());
    w.accounts[DISABLED] = true;
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject(ALLOWED);
    // and an active account switched off is refused on its very next request (no minute of grace)
    w.accounts[DISABLED] = false;
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject(INACTIVE_ACCOUNT);
  });

  it('inactive membership but a valid session assignment: allowed through the assignment; an assignment-only person too', async () => {
    const { auth } = build();
    await expect(auth.authenticate(realtimeData(S2), await tokenFor(INACTIVE_ASSIGNED))).resolves.toMatchObject(ALLOWED);
    await expect(auth.authenticate(realtimeData(S1), await tokenFor(ASSIGNEE))).resolves.toMatchObject(ALLOWED);
  });

  it('other case: denied, even when the token names it and the box holds it (the person has no standing there)', async () => {
    const { db, auth } = build();
    const token = await tokenFor(ACTIVE);
    await expect(auth.authenticate(realtimeData(S_OTHER), token)).resolves.toMatchObject(NOT_MEMBER);
    // a request reaching both cases needs standing in both
    const both = req('GET', '/session/realtimedatabysesid', { nSesid: S1, nCaseid: OTHER_CASE });
    await expect(auth.authenticate(both, token)).resolves.toMatchObject(NOT_MEMBER);
    expect(db.rowQuery).toHaveBeenCalledWith(CASES_LIST_AUDIENCE_SQL, [[CASE, OTHER_CASE], ACTIVE]);
    // a case the token does not name stays refused by the token's own scope, as before
    const narrow = await tokenFor(ACTIVE, { cases: [CASE] });
    await expect(auth.authenticate(realtimeData(S_OTHER), narrow)).resolves.toMatchObject(NOT_MEMBER);
  });

  it('access ended, CASE_ACCESS_ENFORCE on: denied, team row or not', async () => {
    const { auth } = build();
    await expect(auth.authenticate(realtimeData(S1), await tokenFor(ENDED))).resolves.toMatchObject(NOT_MEMBER);
  });

  it('authorised venue-box operator (an active member signed in on the box): normal operation on reads, writes and the code tables', async () => {
    const { db, auth } = build();
    const token = await tokenFor(ACTIVE);
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject(ALLOWED);
    await expect(auth.authenticate(req('POST', '/fact/insertHighlights', { nCaseid: CASE, nSessionid: S1 }), token)).resolves.toMatchObject(ALLOWED);
    await expect(auth.authenticate(req('POST', '/factsheet/save', { nFSid: FACT, nSesid: S1 }), token)).resolves.toMatchObject(ALLOWED);
    await expect(auth.authenticate(req('GET', '/issue/dynamiccombo?nCategoryid=22', { nCategoryid: '22' }), token)).resolves.toMatchObject({ ...ALLOWED, edge: { cases: [] } });
    // the authenticator only reads: nothing is written about the person or the box
    expect(db.executeRef).not.toHaveBeenCalled();
    // the box's own room-code / operator token stays a box-local credential, refused here as before
    const boxToken = await signEdgeBoxToken(edgeRoomTokenClaims({ nEdgeid: BOX, nUserid: ACTIVE, nSesid: S1, mintedBy: ACTIVE, nowMs: NOW_MS }), new Uint8Array(32).fill(7));
    await expect(auth.authenticate(realtimeData(S1), boxToken)).resolves.toMatchObject({ ok: false, status: 401, cCode: 'box_token_refused' });
  });

  it('deactivating one participant does not touch the box or anyone else: the next participant on the same box is served', async () => {
    const { w, auth } = build();
    const token = await tokenFor(ACTIVE);
    w.team.find((r) => r.nUserid === INACTIVE_ASSIGNED)!.cStatus = 'I';
    w.accounts[DISABLED] = false;
    await expect(auth.authenticate(realtimeData(S1), await tokenFor(DISABLED))).resolves.toMatchObject(INACTIVE_ACCOUNT);
    await expect(auth.authenticate(realtimeData(S1), await tokenFor(INACTIVE))).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(realtimeData(S1), token)).resolves.toMatchObject(ALLOWED);
    await expect(auth.authenticate(realtimeData(S2), await tokenFor(INACTIVE_ASSIGNED))).resolves.toMatchObject(ALLOWED);
  });

  it('a code-table read (caseless) needs standing in at least one case the box holds (switch on: not ended)', async () => {
    const { auth } = build();
    const codes = req('GET', '/issue/dynamiccombo?nCategoryid=22', { nCategoryid: '22' });
    await expect(auth.authenticate(codes, await tokenFor(INACTIVE))).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(codes, await tokenFor(ENDED))).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(codes, await tokenFor(INACTIVE_ASSIGNED))).resolves.toMatchObject({ ...ALLOWED, edge: { cases: [] } });
  });

  it('a membership look-up that fails refuses (503 check_unavailable), never passes', async () => {
    const { db, auth } = build();
    const real = db.rowQuery.getMockImplementation()!;
    db.rowQuery.mockImplementation(async (text: string, params: any[]) => (text === CASES_LIST_AUDIENCE_SQL ? { success: false, error: 'db down' } : real(text, params)));
    await expect(auth.authenticate(realtimeData(S1), await tokenFor(ACTIVE))).resolves.toMatchObject({ ok: false, status: 503, cCode: 'check_unavailable' });
    db.rowQuery.mockImplementation(async (text: string, params: any[]) => {
      if (text === CASES_LIST_AUDIENCE_SQL) throw new Error('connection reset');
      return real(text, params);
    });
    await expect(auth.authenticate(req('GET', '/issue/dynamiccombo', { nCategoryid: '22' }), await tokenFor(ACTIVE))).resolves.toMatchObject({ ok: false, status: 503, cCode: 'check_unavailable' });
  });
});

/*
 * Fix round 3b (M1, coordinator ruling 2026-12-05): the ended test of the standing check follows CASE_ACCESS_ENFORCE,
 * as the rest of the access limit does; with the switch off production behaves as before this round for an ended
 * person on the non-session relay rows. The account, the active team row or assignment, and the session rule behind
 * the session routes are checked with the switch off too.
 */
describe('M1: the ended test of the standing check follows CASE_ACCESS_ENFORCE; every other test does not', () => {
  const factDetail = () => req('GET', `/factsheet/detail?nFSid=${FACT}`, { nFSid: FACT });
  const issueList = () => req('GET', `/issue/issuelist_V2?nCaseid=${CASE}`, { nCaseid: CASE });
  const codes = () => req('GET', '/issue/dynamiccombo?nCategoryid=22', { nCategoryid: '22' });

  it('switch off: an ended active member is served on non-session relay rows (by FACT, by case, a code table); the text asked has no ended test', async () => {
    setSwitch(false);
    const { db, auth } = build();
    const token = await tokenFor(ENDED);
    await expect(auth.authenticate(factDetail(), token)).resolves.toMatchObject({ ...ALLOWED, userId: ENDED, edge: { cases: [CASE] } });
    await expect(auth.authenticate(issueList(), token)).resolves.toMatchObject({ ...ALLOWED, userId: ENDED, edge: { cases: [CASE] } });
    await expect(auth.authenticate(codes(), token)).resolves.toMatchObject({ ...ALLOWED, edge: { cases: [] } });
    expect(db.rowQuery).toHaveBeenCalledWith(CASES_LIST_AUDIENCE_LIMIT_OFF_SQL, [[CASE], ENDED]);
    expect(db.rowQuery).not.toHaveBeenCalledWith(CASES_LIST_AUDIENCE_SQL, expect.anything());
  });

  it('switch on: the same ended member is refused (403 case_not_allowed) on the same rows; the text asked carries the ended test', async () => {
    setSwitch(true);
    const { db, auth } = build();
    const token = await tokenFor(ENDED);
    await expect(auth.authenticate(factDetail(), token)).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(issueList(), token)).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(codes(), token)).resolves.toMatchObject(NOT_MEMBER);
    expect(db.rowQuery).toHaveBeenCalledWith(CASES_LIST_AUDIENCE_SQL, [[CASE], ENDED]);
    expect(db.rowQuery).not.toHaveBeenCalledWith(CASES_LIST_AUDIENCE_LIMIT_OFF_SQL, expect.anything());
  });

  it('the switch is read on every request: the SAME token is served, refused when the switch turns on, served again when it turns off', async () => {
    const { auth } = build();
    const token = await tokenFor(ENDED);
    setSwitch(false);
    await expect(auth.authenticate(factDetail(), token)).resolves.toMatchObject(ALLOWED);
    setSwitch(true);
    await expect(auth.authenticate(factDetail(), token)).resolves.toMatchObject(NOT_MEMBER);
    setSwitch(false);
    await expect(auth.authenticate(factDetail(), token)).resolves.toMatchObject(ALLOWED);
    // anything but the exact text 'true' is off, as for the interceptor
    process.env.CASE_ACCESS_ENFORCE = 'TRUE';
    await expect(auth.authenticate(factDetail(), token)).resolves.toMatchObject(ALLOWED);
  });

  it('switch off: current permissions still decide: disabled account 401, inactive unassigned 403, other case 403; active member and assignment served', async () => {
    setSwitch(false);
    const { db, auth } = build();
    await expect(auth.authenticate(factDetail(), await tokenFor(DISABLED))).resolves.toMatchObject(INACTIVE_ACCOUNT);
    await expect(auth.authenticate(factDetail(), await tokenFor(INACTIVE))).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(codes(), await tokenFor(INACTIVE))).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(realtimeData(S_OTHER), await tokenFor(ACTIVE))).resolves.toMatchObject(NOT_MEMBER);
    await expect(auth.authenticate(factDetail(), await tokenFor(ACTIVE))).resolves.toMatchObject(ALLOWED);
    await expect(auth.authenticate(factDetail(), await tokenFor(INACTIVE_ASSIGNED))).resolves.toMatchObject(ALLOWED);
    await expect(auth.authenticate(factDetail(), await tokenFor(ASSIGNEE))).resolves.toMatchObject(ALLOWED);
    expect(db.rowQuery).toHaveBeenCalledWith(EDGE_USER_ACTIVE_SQL, [DISABLED]);
  });

  it('switch off: a failed standing look-up still refuses (503 check_unavailable), never passes', async () => {
    setSwitch(false);
    const { db, auth } = build();
    const real = db.rowQuery.getMockImplementation()!;
    db.rowQuery.mockImplementation(async (text: string, params: any[]) => {
      if (text === CASES_LIST_AUDIENCE_LIMIT_OFF_SQL) throw new Error('connection reset');
      return real(text, params);
    });
    await expect(auth.authenticate(factDetail(), await tokenFor(ACTIVE))).resolves.toMatchObject({ ok: false, status: 503, cCode: 'check_unavailable' });
    await expect(auth.authenticate(codes(), await tokenFor(ACTIVE))).resolves.toMatchObject({ ok: false, status: 503, cCode: 'check_unavailable' });
  });
});

/** Every edge-allowlisted route that opens a session (callerCanSeeSession behind it), with the session it names. */
const SESSION_ROUTES: Array<[string, string, (nSesid: string) => Record<string, any>]> = [
  ['GET', '/session/activesession/detail', (nSesid) => ({ nSesid })],
  ['GET', '/session/realtimedatabysesid', (nSesid) => ({ nSesid })],
  ['GET', '/feed/pages/total', (nSesid) => ({ nSesid })],
  ['GET', '/feed/pages/data', (nSesid) => ({ nSesid, pages: '[1]' })],
  ['POST', '/fact/insertHighlights', (nSesid) => ({ nCaseid: CASE, nSessionid: nSesid, cNote: 'x' })],
  ['GET', '/fact/livecapture-context', (nSesid) => ({ nSesid })],
  ['POST', '/fact/captureline', (nSesid) => ({ nSesid })],
  ['POST', '/fact/insertquickfact', (nSesid) => ({ nCaseid: CASE, nSesid })],
  ['POST', '/fact/insertfact', (nSesid) => ({ nCaseid: CASE, nSesid })],
];

describe('F2 on each edge-allowlisted session route, through RealtimeAuthMiddleware', () => {
  async function run(method: string, url: string, fields: Record<string, any>, who: string) {
    const { db, redis, auth } = build();
    const mw = new RealtimeAuthMiddleware(redis as any, { get: () => undefined } as any, db as any);
    (mw as any).edgeTokenAuth = auth;
    const token = await tokenFor(who);
    const r: any = { ...req(method, url, fields), headers: { authorization: `Bearer ${token}` }, ip: '198.51.100.4' };
    const res: any = { status: jest.fn(() => res), json: jest.fn(() => res) };
    const next = jest.fn();
    await mw.use(r, res, next);
    return { next, status: res.status.mock.calls[0]?.[0], body: res.json.mock.calls[0]?.[0], req: r };
  }

  describe.each(SESSION_ROUTES)('%s %s', (method, url, fields) => {
    it('an inactive, unassigned team member is refused (403 case_not_allowed), the route never runs', async () => {
      const out = await run(method, url, fields(S1), INACTIVE);
      expect([out.status, out.body?.cCode, out.next.mock.calls.length]).toEqual([403, 'case_not_allowed', 0]);
    });

    it('an active member is served as the token user, never an admin', async () => {
      const out = await run(method, url, fields(S1), ACTIVE);
      expect([out.status, out.next.mock.calls.length]).toEqual([undefined, 1]);
      expect(out.req.user).toEqual({ userId: ACTIVE, isAdmin: false });
    });

    it('a person assigned to the session (team row inactive) is served', async () => {
      const out = await run(method, url, fields(S2), INACTIVE_ASSIGNED);
      expect([out.status, out.next.mock.calls.length]).toEqual([undefined, 1]);
    });
  });
});
