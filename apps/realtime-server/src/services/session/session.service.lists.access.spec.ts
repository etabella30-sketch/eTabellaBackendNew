import { SessionController } from '../../controllers/session/session.controller';
import { CASES_SESSIONS_AUDIENCE_BATCH_SQL, SESSIONS_ACCESS_BATCH_SQL } from './session-access-gate';
import { SessionService } from './session.service';

/*
 * Task 20: session/list, session/todaysessions and session/caselist hand cUnicuserid (a realtime operator code, not a
 * user) to et_realtime_sessionlist / et_realtime_todays_sessions / et_realtime_caselist, which list that code's
 * sessions (or their cases) in every case, whoever asks (Part A: a member of another case got case A's sessions).
 * The SPs name no case before they run, so the routes now cut their rows to what the token user (req.user, set by
 * RealtimeAuthMiddleware) may see, by the rules realtime-server already applies elsewhere:
 *  - sessions: visibleSessionIds (SESSIONS_ACCESS_BATCH_SQL, the socket / session-read rule): assigned to the session
 *    or on its case's team, access to the case not ended, session not deleted;
 *  - cases: casesCallerCanList (CASES_SESSIONS_AUDIENCE_BATCH_SQL, getSessionsByCaseIds' rule).
 * A global admin keeps every row; no user, or a failed look-up, gives no row. Real controller and service; the
 * database is a stand-in answering the two batch rules from the tables below.
 *
 * Task 20 fix round 1 (review I2, owner 2026-12-05 "Yes, refuse inactive"): on these lists the team path needs an
 * ACTIVE TeamRelation row (cStatus 'A'); the assignment path and the platform admin are unchanged. The stand-in reads
 * the rule's text: it applies the active test only when the TeamRelation clause carries it, so a route still running
 * the any-status text fails here.
 */

const ME = '11111111-1111-4111-8111-111111111111';
const ENDED_ME = '44444444-4444-4444-8444-444444444444';
const INACTIVE = '55555555-5555-4555-8555-555555555555'; // CASE team row with cStatus 'I', no assignment
const INACTIVE_ASSIGNED = '99999999-9999-4999-8999-999999999999'; // CASE team row with cStatus 'I', assigned to S_MINE2
const CASE = '66666666-6666-4666-8666-666666666666';
const OTHER_CASE = '77777777-7777-4777-8777-777777777777';
const ASSIGNED_CASE = '88888888-8888-4888-8888-888888888888';
const S_MINE = 'a1111111-1111-4111-8111-111111111111'; // a session of CASE
const S_MINE2 = 'a1111111-1111-4111-8111-111111111112'; // another session of CASE
const S_OTHER = 'a2222222-2222-4222-8222-222222222222'; // a session of OTHER_CASE
const S_ASSIGNED = 'a3333333-3333-4333-8333-333333333333'; // a session of ASSIGNED_CASE, ME assigned to it

const SESSION_CASE: Record<string, string> = { [S_MINE]: CASE, [S_MINE2]: CASE, [S_OTHER]: OTHER_CASE, [S_ASSIGNED]: ASSIGNED_CASE };
/** TeamRelation rows: case -> user -> cStatus. */
const TEAM: Record<string, Record<string, string>> = { [CASE]: { [ME]: 'A', [ENDED_ME]: 'A', [INACTIVE]: 'I', [INACTIVE_ASSIGNED]: 'I' } };
const ASSIGNED: Record<string, string[]> = { [S_ASSIGNED]: [ME], [S_MINE2]: [INACTIVE_ASSIGNED] };
const ENDED: Record<string, string[]> = { [CASE]: [ENDED_ME] };

const norm = (sql: string) => sql.replace(/\s+/g, ' ').trim();
const ACTIVE_TEAM = `t."cStatus" = 'A'`;
/** The any-status text with the active test added to its TeamRelation clause only (the d. assignment clause is untouched). */
function withActiveTeam(sql: string): string {
  const text = norm(sql);
  const at = 't."nUserid" = $2 AND NOT';
  if (text.split(at).length !== 2) throw new Error('the TeamRelation clause is not where the rule keeps it');
  return text.replace(at, `t."nUserid" = $2 AND ${ACTIVE_TEAM} AND NOT`);
}

const SESSION_ROWS = [S_MINE, S_OTHER, S_ASSIGNED, S_MINE2].map((nSesid) => ({ nSesid, cName: `secret ${nSesid.slice(-1)}`, nCaseid: SESSION_CASE[nSesid] }));
const CASE_ROWS = [CASE, OTHER_CASE, ASSIGNED_CASE].map((nCaseid) => ({ nCaseid, cCasename: `secret case ${nCaseid.slice(0, 1)}`, nSectionid: 'x' }));

function build(opts: { lookup?: 'fail' | 'throw' } = {}) {
  const onTeam = (nCaseid: string, user: string, activeOnly: boolean) => {
    const status = (TEAM[nCaseid] || {})[user];
    return status !== undefined && (!activeOnly || status === 'A');
  };
  const sessionVisible = (id: string, user: string, activeOnly: boolean) => {
    const nCaseid = SESSION_CASE[id];
    if (!nCaseid || (ENDED[nCaseid] || []).includes(user)) return false;
    return (ASSIGNED[id] || []).includes(user) || onTeam(nCaseid, user, activeOnly);
  };
  const caseListable = (nCaseid: string, user: string, activeOnly: boolean) => {
    if ((ENDED[nCaseid] || []).includes(user)) return false;
    return onTeam(nCaseid, user, activeOnly)
      || Object.keys(ASSIGNED).some((s) => SESSION_CASE[s] === nCaseid && ASSIGNED[s].includes(user));
  };
  const db = {
    rowQuery: jest.fn(async (text: string, params: any[]) => {
      if (opts.lookup === 'fail') return { success: false, error: 'relation "secret_table" does not exist' };
      if (opts.lookup === 'throw') throw new Error('connect ECONNREFUSED 10.0.0.9:5432');
      const [ids, user] = params;
      const activeOnly = text.includes(ACTIVE_TEAM);
      if (text.includes('r."nSesid" = ANY($1::uuid[])')) return { success: true, data: ids.filter((id: string) => sessionVisible(id, user, activeOnly)).map((nSesid: string) => ({ nSesid })) };
      if (text.includes('unnest($1::uuid[]) AS c(id)')) return { success: true, data: ids.filter((id: string) => caseListable(id, user, activeOnly)).map((nCaseid: string) => ({ nCaseid })) };
      throw new Error(`unexpected query: ${text}`);
    }),
    executeRef: jest.fn(async (fn: string) => ({ success: true, data: [fn === 'realtime_caselist' ? CASE_ROWS : SESSION_ROWS] })),
  };
  const svc: SessionService = new (SessionService as any)(db, {}, {}, {}, {}, {}, {}, { get: () => undefined }, {}, {}, {}, {});
  const ctrl = new SessionController(svc, {} as any, {} as any);
  const req = (user: any) => ({ user }) as any;
  return { db, ctrl, req };
}

const member = { userId: ME, isAdmin: false };
const ended = { userId: ENDED_ME, isAdmin: false };
const inactive = { userId: INACTIVE, isAdmin: false };
const inactiveAssigned = { userId: INACTIVE_ASSIGNED, isAdmin: false };
const admin = { userId: ME, isAdmin: true };
const ids = (rows: any) => rows.map((row: any) => row.nSesid ?? row.nCaseid);

/**
 * [route, controller method, SP, query, the ids `member` keeps, the ids `ended` keeps, the any-status rule the list
 * rule extends (fix round 1: the same text with the active test on its TeamRelation clause), the ids
 * `inactiveAssigned` keeps (its assignment only)]
 */
const ROUTES: Array<[string, string, string, Record<string, any>, string[], string[], string, string[]]> = [
  ['session/list', 'getList', 'realtime_sessionlist', { pageNumber: 1, cUnicuserid: 'ropqr1x1yu' }, [S_MINE, S_ASSIGNED, S_MINE2], [], SESSIONS_ACCESS_BATCH_SQL, [S_MINE2]],
  ['session/todaysessions', 'toSessions', 'realtime_todays_sessions', { dDate: '2025-04-04', cUnicuserid: 'ropqr1x1yu' }, [S_MINE, S_ASSIGNED, S_MINE2], [], SESSIONS_ACCESS_BATCH_SQL, [S_MINE2]],
  ['session/caselist', 'getCaseList', 'realtime_caselist', { cUnicuserid: 'ropqr1x1yu' }, [CASE, ASSIGNED_CASE], [], CASES_SESSIONS_AUDIENCE_BATCH_SQL, [CASE]],
];

describe('realtime session lists keyed by cUnicuserid keep only what the caller may see (Task 20)', () => {
  describe.each(ROUTES)('%s', (_route, method, sp, query, mine, endedKeeps, rule, inactiveAssignedKeeps) => {
    it('drops the rows of cases the caller is not on (an assigned session or its case kept), in the SP\'s order; SP arguments unchanged', async () => {
      const { db, ctrl, req } = build();
      const res = await (ctrl as any)[method]({ ...query }, req(member));
      expect(ids(res)).toEqual(mine);
      expect(db.executeRef.mock.calls).toEqual([[sp, query]]);
      expect(db.rowQuery).toHaveBeenCalledTimes(1);
      // Fix round 1: the any-status rule (`rule`) plus the active test on its TeamRelation clause, nothing else.
      expect(norm(db.rowQuery.mock.calls[0][0])).toBe(withActiveTeam(rule));
      expect(db.rowQuery.mock.calls[0][1][1]).toBe(ME);
    });

    it('an ended member keeps nothing of the ended case', async () => {
      const { ctrl, req } = build();
      expect(ids(await (ctrl as any)[method]({ ...query }, req(ended)))).toEqual(endedKeeps);
    });

    it('fix round 1: an inactive team member with no assignment keeps nothing of that case; one also assigned keeps only the assignment', async () => {
      const { ctrl, req } = build();
      expect(ids(await (ctrl as any)[method]({ ...query }, req(inactive)))).toEqual([]);
      expect(ids(await (ctrl as any)[method]({ ...query }, req(inactiveAssigned)))).toEqual(inactiveAssignedKeeps);
    });

    it('a global admin keeps every row, no look-up', async () => {
      const { db, ctrl, req } = build();
      const res = await (ctrl as any)[method]({ ...query }, req(admin));
      expect(res.length).toBe(sp === 'realtime_caselist' ? CASE_ROWS.length : SESSION_ROWS.length);
      expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('no user, or a failed look-up, gives no row and no database text', async () => {
      for (const [opts, user] of [[{}, undefined], [{ lookup: 'fail' }, member], [{ lookup: 'throw' }, member]] as const) {
        const { ctrl, req } = build(opts as any);
        const res = await (ctrl as any)[method]({ ...query }, req(user));
        expect(res).toEqual([]);
      }
    });

    it('checks the token user (req.user), whatever the query carries', async () => {
      const { db, ctrl, req } = build();
      await (ctrl as any)[method]({ ...query, nUserid: 'x', nMasterid: 'y' }, req(member));
      expect(db.rowQuery.mock.calls[0][1][1]).toBe(ME);
    });

    it('a failed SP keeps its old answer; no look-up', async () => {
      const { db, ctrl, req } = build();
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'x' } as any);
      expect(await (ctrl as any)[method]({ ...query }, req(member))).toMatchObject({ msg: -1, value: 'Failed to fetch' });
      expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('an empty page stays empty, no look-up', async () => {
      const { db, ctrl, req } = build();
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[]] } as any);
      expect(await (ctrl as any)[method]({ ...query }, req(member))).toEqual([]);
      expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('a row with no usable id is dropped for a non-admin (fails closed); an upper-case id still matches', async () => {
      const { db, ctrl, req } = build();
      const key = sp === 'realtime_caselist' ? 'nCaseid' : 'nSesid';
      const allowedId = mine[0];
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[
        { [key]: allowedId.toUpperCase() }, { [key]: null }, {}, { [key]: 'not-a-uuid' }, null,
      ]] } as any);
      expect(ids(await (ctrl as any)[method]({ ...query }, req(member)))).toEqual([allowedId.toUpperCase()]);
    });
  });
});
