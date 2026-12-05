import { CASES_LIST_AUDIENCE_SQL, SESSIONS_LIST_ACCESS_SQL } from '@app/permissions';
import { SESSION_ACCESS_ANY_STATUS_SQL } from '../../events/realtime-socket-access';
import {
  CASES_SESSIONS_AUDIENCE_BATCH_SQL,
  casesCallerCanList,
  casesCallerMayList,
  SESSIONS_ACCESS_BATCH_SQL,
  sessionsCallerMayList,
  visibleSessionIds,
} from './session-access-gate';

/*
 * Task 20 fix round 1 (review I2, owner 2026-12-05 "Yes, refuse inactive"): session/list, session/todaysessions and
 * session/caselist list a case's sessions only to an active team member, a person assigned to the session, or a global
 * admin. Their rules (@app/permissions SESSIONS_LIST_ACCESS_SQL / CASES_LIST_AUDIENCE_SQL) are this app's any-status
 * rules with the active test added to the TeamRelation clause, nothing else. The any-status rules stay for their other
 * callers (transcript reads, session/getSessionsByCaseIds): visibleSessionIds and casesCallerCanList are unchanged.
 *
 * Fix round 2, F1 (owner "Yes, refuse those too"): session/getSessionsByCaseIds needs the active row too, so its text
 * (CASES_SESSIONS_AUDIENCE_BATCH_SQL, casesCallerCanList) IS CASES_LIST_AUDIENCE_SQL now: one case-list rule. The
 * transcript reads followed in the next commit: visibleSessionIds' text (SESSIONS_ACCESS_BATCH_SQL) IS
 * SESSIONS_LIST_ACCESS_SQL: one session-list rule.
 */

const ME = '11111111-1111-4111-8111-111111111111';
const SES_A = 'a1111111-1111-4111-8111-111111111111';
const SES_B = 'a2222222-2222-4222-8222-222222222222';

const norm = (sql: string) => sql.replace(/\s+/g, ' ').trim();
function withActiveTeam(sql: string): string {
  const text = norm(sql);
  const at = 't."nUserid" = $2 AND NOT';
  expect(text.split(at).length).toBe(2);
  return text.replace(at, `t."nUserid" = $2 AND t."cStatus" = 'A' AND NOT`);
}

function db(answer: (text: string, params: any[]) => any) {
  return { rowQuery: jest.fn(async (text: string, params: any[]) => answer(text, params)) };
}

describe('session-list rules (fix round 1)', () => {
  it('are the any-status session rules with the active test on the TeamRelation clause only', () => {
    // The any-status session rule kept for edge-token requests, as a list: the id test is the only other difference.
    const anyStatusList = norm(SESSION_ACCESS_ANY_STATUS_SQL)
      .replace('SELECT 1 FROM "RSessionMaster" r WHERE r."nSesid" = $1 ', 'SELECT r."nSesid" FROM "RSessionMaster" r WHERE r."nSesid" = ANY($1::uuid[]) ')
      .replace(/ LIMIT 1$/, '');
    expect(norm(SESSIONS_LIST_ACCESS_SQL)).toBe(withActiveTeam(anyStatusList));
    // Fix round 2, F1: the case-list text of session/getSessionsByCaseIds and the session-list text of the transcript
    // reads are these two, active test included.
    expect(CASES_SESSIONS_AUDIENCE_BATCH_SQL).toBe(CASES_LIST_AUDIENCE_SQL);
    expect(SESSIONS_ACCESS_BATCH_SQL).toBe(SESSIONS_LIST_ACCESS_SQL);
  });

  it.each([
    ['sessionsCallerMayList', sessionsCallerMayList, SESSIONS_LIST_ACCESS_SQL, 'nSesid'],
    ['casesCallerMayList', casesCallerMayList, CASES_LIST_AUDIENCE_SQL, 'nCaseid'],
  ] as const)('%s: one query with the token user and the lower-cased ids; admin, no user, failures', async (_name, fn, sql, key) => {
    const ok = db((_text, params) => ({ success: true, data: [{ [key]: params[0][0].toUpperCase() }] }));
    expect([...(await fn(ok, { userId: ME, isAdmin: false } as any, [SES_A.toUpperCase(), SES_B, 'x', null]))]).toEqual([SES_A]);
    expect(ok.rowQuery.mock.calls).toEqual([[sql, [[SES_A, SES_B], ME]]]);

    const admin = db(() => { throw new Error('not asked'); });
    expect([...(await fn(admin, { userId: ME, isAdmin: true } as any, [SES_A, SES_B]))]).toEqual([SES_A, SES_B]);
    expect(admin.rowQuery).not.toHaveBeenCalled();

    expect((await fn(ok, undefined, [SES_A])).size).toBe(0);
    expect((await fn(db(() => ({ success: false, error: 'x' })), { userId: ME, isAdmin: false } as any, [SES_A])).size).toBe(0);
    expect((await fn(db(() => { throw new Error('down'); }), { userId: ME, isAdmin: false } as any, [SES_A])).size).toBe(0);
  });

  it('visibleSessionIds runs the session-list rule; casesCallerCanList runs the case-list rule (fix round 2, F1)', async () => {
    const seen: string[] = [];
    const any = db((text) => { seen.push(text); return { success: true, data: [] }; });
    await visibleSessionIds(any, { userId: ME, isAdmin: false } as any, [SES_A]);
    await casesCallerCanList(any, { userId: ME, isAdmin: false } as any, [SES_A]);
    expect(seen).toEqual([SESSIONS_LIST_ACCESS_SQL, CASES_LIST_AUDIENCE_SQL]);
  });
});
