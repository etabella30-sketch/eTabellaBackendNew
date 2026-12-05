import { ForbiddenException } from '@nestjs/common';
import { SESSION_ACCESS_ANY_STATUS_SQL, SESSION_ACCESS_SQL } from '../../events/realtime-socket-access';
import {
  CASE_MEMBER_SQL,
  CASE_SESSIONS_AUDIENCE_SQL,
  CASES_SESSIONS_AUDIENCE_BATCH_SQL,
  LIVE_SESSION_MAX_AGE_HOURS,
  LIVE_SESSIONS_SQL,
  SESSIONS_ACCESS_BATCH_SQL,
  assertCallerCanSeeSessions,
  callerCanSeeSession,
  caseOfSession,
  sessionIsLive,
} from './session-access-gate';

const ME = '11111111-1111-4111-8111-111111111111';
const SES = '33333333-3333-4333-8333-333333333333';
const OTHER_SES = '44444444-4444-4444-8444-444444444444';
const CASE = '66666666-6666-4666-8666-666666666666';
const OTHER_CASE = '77777777-7777-4777-8777-777777777777';

const me = { userId: ME, isAdmin: false };

/**
 * rowQuery stub: `visible` are the sessions the membership SQL answers yes for, `cases` maps a
 * session to its RSessionMaster.nCaseid.
 */
function stubDb(visible: string[], cases: Record<string, string> = {}) {
  return {
    rowQuery: jest.fn(async (text: string, params: any[]) => {
      if (text === SESSION_ACCESS_SQL) {
        return { success: true, data: visible.includes(params[0]) ? [{ '?column?': 1 }] : [] };
      }
      if (text.includes('"nCaseid" FROM "RSessionMaster"')) {
        return { success: true, data: cases[params[0]] ? [{ nCaseid: cases[params[0]] }] : [] };
      }
      throw new Error(`unexpected query: ${text}`);
    }),
  };
}

describe('callerCanSeeSession (HTTP use of the socket membership rule)', () => {
  it('runs the socket SESSION_ACCESS_SQL with the session and the token user', async () => {
    const db = stubDb([SES]);
    await expect(callerCanSeeSession(db, me, SES)).resolves.toBe(true);
    expect(db.rowQuery).toHaveBeenCalledWith(SESSION_ACCESS_SQL, [SES, ME]);
  });

  it('refuses a session the membership SQL does not return', async () => {
    await expect(callerCanSeeSession(stubDb([]), me, SES)).resolves.toBe(false);
  });

  it('lets a global admin through without a query', async () => {
    const db = stubDb([]);
    await expect(callerCanSeeSession(db, { userId: ME, isAdmin: true }, SES)).resolves.toBe(true);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('refuses a missing user, a non-UUID id and a failed lookup without trusting anything', async () => {
    const db = stubDb([SES]);
    await expect(callerCanSeeSession(db, undefined, SES)).resolves.toBe(false);
    await expect(callerCanSeeSession(db, { userId: '', isAdmin: true }, SES)).resolves.toBe(false);
    await expect(callerCanSeeSession(db, me, '../x')).resolves.toBe(false);
    await expect(callerCanSeeSession(db, me, null)).resolves.toBe(false);
    expect(db.rowQuery).not.toHaveBeenCalled();
    const failing = { rowQuery: jest.fn().mockResolvedValue({ success: false, error: 'db down' }) };
    await expect(callerCanSeeSession(failing, me, SES)).resolves.toBe(false);
    const throwing = { rowQuery: jest.fn().mockRejectedValue(new Error('connection reset')) };
    await expect(callerCanSeeSession(throwing, me, SES)).resolves.toBe(false);
  });

  it('does not carry a positive answer over to the next request', async () => {
    const db = stubDb([SES]);
    await callerCanSeeSession(db, me, SES);
    await callerCanSeeSession(db, me, SES);
    expect(db.rowQuery).toHaveBeenCalledTimes(2);
  });
});

describe('assertCallerCanSeeSessions', () => {
  it('passes when the caller can see every session given and they belong to nCaseid', async () => {
    const db = stubDb([SES, OTHER_SES], { [SES]: CASE, [OTHER_SES]: CASE });
    await expect(assertCallerCanSeeSessions(db, me, [SES, OTHER_SES], CASE)).resolves.toBeUndefined();
    await expect(assertCallerCanSeeSessions(db, me, [SES, null, undefined, ''], CASE.toUpperCase())).resolves.toBeUndefined();
  });

  it('403 when any given session is not visible to the caller', async () => {
    const db = stubDb([SES], { [SES]: CASE, [OTHER_SES]: CASE });
    await expect(assertCallerCanSeeSessions(db, me, [SES, OTHER_SES], CASE)).rejects.toBeInstanceOf(ForbiddenException);
  });

  it('403 when no session is named at all', async () => {
    await expect(assertCallerCanSeeSessions(stubDb([SES]), me, [null, undefined, ''])).rejects.toBeInstanceOf(ForbiddenException);
  });

  it("403 when a visible session is paired with another case's id", async () => {
    const db = stubDb([SES], { [SES]: CASE });
    await expect(assertCallerCanSeeSessions(db, me, [SES], OTHER_CASE)).rejects.toBeInstanceOf(ForbiddenException);
    await expect(assertCallerCanSeeSessions(db, { userId: ME, isAdmin: true }, [SES], OTHER_CASE)).rejects.toBeInstanceOf(ForbiddenException);
  });

  it('skips the case check only when no nCaseid is sent', async () => {
    const db = stubDb([SES], { [SES]: CASE });
    await expect(assertCallerCanSeeSessions(db, me, [SES])).resolves.toBeUndefined();
    await expect(assertCallerCanSeeSessions(db, me, [SES], null)).resolves.toBeUndefined();
  });
});

describe('caseOfSession', () => {
  it('reads RSessionMaster.nCaseid with a parametrised id and returns null on a miss or a failure', async () => {
    const db = stubDb([], { [SES]: CASE });
    await expect(caseOfSession(db, SES)).resolves.toBe(CASE);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.not.stringContaining(SES), [SES]);
    await expect(caseOfSession(db, OTHER_SES)).resolves.toBeNull();
    await expect(caseOfSession({ rowQuery: jest.fn().mockResolvedValue({ success: false }) }, SES)).resolves.toBeNull();
    await expect(caseOfSession({ rowQuery: jest.fn().mockRejectedValue(new Error('x')) }, SES)).resolves.toBeNull();
  });
});

describe('sessionIsLive (R3-001: the shared live rule behind the realtimedatabysesid gate)', () => {
  const liveDb = (rows: any[]) => ({ rowQuery: jest.fn().mockResolvedValue({ success: true, data: rows }) });

  it('runs LIVE_SESSIONS_SQL with the one session id and the 18 h window, and reads bLive', async () => {
    const db = liveDb([{ nSesid: SES, bLive: true }]);
    await expect(sessionIsLive(db, SES)).resolves.toBe(true);
    expect(db.rowQuery).toHaveBeenCalledWith(LIVE_SESSIONS_SQL, [[SES], LIVE_SESSION_MAX_AGE_HOURS]);
    expect(LIVE_SESSION_MAX_AGE_HOURS).toBe(18);
    await expect(sessionIsLive(liveDb([{ nSesid: SES, bLive: false }]), SES)).resolves.toBe(false);
  });

  it('is not live for a session the SQL does not return (deleted or unknown)', async () => {
    await expect(sessionIsLive(liveDb([]), SES)).resolves.toBe(false);
  });

  it('fails closed: a failed or throwing lookup counts as live', async () => {
    await expect(sessionIsLive({ rowQuery: jest.fn().mockResolvedValue({ success: false, error: 'x' }) }, SES)).resolves.toBe(true);
    await expect(sessionIsLive({ rowQuery: jest.fn().mockRejectedValue(new Error('x')) }, SES)).resolves.toBe(true);
  });

  it('keeps the live rule to live statuses within the window, in the session zone', () => {
    expect(LIVE_SESSIONS_SQL).toContain(`r."cStatus" IN ('R', 'A', 'L')`);
    expect(LIVE_SESSIONS_SQL).toContain(`r."dDelDt" IS NULL`);
    expect(LIVE_SESSIONS_SQL).toContain('make_interval(hours => $2::int)');
    expect(LIVE_SESSIONS_SQL).toContain('r."cTimezone"');
  });
});

/**
 * Per-case access limit: a person whose access to the case has ended (public.et_case_access_ended) is not let in
 * by a team row NOR by a session assignment. The texts are pinned whole so a clause cannot move out of its branch.
 */
describe('the access-limit clause in the session access SQL', () => {
  const norm = (sql: string) => sql.replace(/\s+/g, ' ').trim();

  // Task 20 fix round 2, F1 (owner "Yes, refuse those too"): the socket / session-open rule needs an ACTIVE team row.
  it('SESSION_ACCESS_SQL', () => {
    expect(norm(SESSION_ACCESS_SQL)).toBe(norm(`SELECT 1 FROM "RSessionMaster" r
 WHERE r."nSesid" = $1 AND r."dDelDt" IS NULL
   AND (EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $2
                   AND NOT public.et_case_access_ended($2, r."nCaseid"))
     OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $2 AND t."cStatus" = 'A'
                   AND NOT public.et_case_access_ended($2, r."nCaseid")))
 LIMIT 1`));
  });

  // The edge-token requests' text (unchanged on purpose): the same rule without the active test, nothing else.
  it('SESSION_ACCESS_ANY_STATUS_SQL is SESSION_ACCESS_SQL without the active test, nothing else', () => {
    expect(norm(SESSION_ACCESS_ANY_STATUS_SQL)).toBe(norm(`SELECT 1 FROM "RSessionMaster" r
 WHERE r."nSesid" = $1 AND r."dDelDt" IS NULL
   AND (EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $2
                   AND NOT public.et_case_access_ended($2, r."nCaseid"))
     OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $2
                   AND NOT public.et_case_access_ended($2, r."nCaseid")))
 LIMIT 1`));
    expect(norm(SESSION_ACCESS_SQL).split(` AND t."cStatus" = 'A'`)).toHaveLength(2);
    expect(norm(SESSION_ACCESS_SQL).replace(` AND t."cStatus" = 'A'`, '')).toBe(norm(SESSION_ACCESS_ANY_STATUS_SQL));
  });

  // Task 20 fix round 2, F1: the transcript list / path text needs an ACTIVE team row too (it is SESSIONS_LIST_ACCESS_SQL).
  it('SESSIONS_ACCESS_BATCH_SQL', () => {
    expect(norm(SESSIONS_ACCESS_BATCH_SQL)).toBe(norm(`SELECT r."nSesid" FROM "RSessionMaster" r
 WHERE r."nSesid" = ANY($1::uuid[]) AND r."dDelDt" IS NULL
   AND (EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $2
                   AND NOT public.et_case_access_ended($2, r."nCaseid"))
     OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $2 AND t."cStatus" = 'A'
                   AND NOT public.et_case_access_ended($2, r."nCaseid")))`));
  });

  // Task 20 fix round 2, F1 (owner "Yes, refuse those too"): the two case-list texts need an ACTIVE team row.
  it('CASE_SESSIONS_AUDIENCE_SQL', () => {
    expect(norm(CASE_SESSIONS_AUDIENCE_SQL)).toBe(norm(`SELECT 1
 WHERE EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2 AND t."cStatus" = 'A'
                  AND NOT public.et_case_access_ended($2, $1))
    OR EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = $1 AND r."dDelDt" IS NULL AND d."nUserid" = $2
                  AND NOT public.et_case_access_ended($2, $1))`));
  });

  it('CASES_SESSIONS_AUDIENCE_BATCH_SQL', () => {
    expect(norm(CASES_SESSIONS_AUDIENCE_BATCH_SQL)).toBe(norm(`SELECT c.id AS "nCaseid" FROM unnest($1::uuid[]) AS c(id)
 WHERE EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = c.id AND t."nUserid" = $2 AND t."cStatus" = 'A'
                  AND NOT public.et_case_access_ended($2, c.id))
    OR EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = c.id AND r."dDelDt" IS NULL AND d."nUserid" = $2
                  AND NOT public.et_case_access_ended($2, c.id))`));
  });

  it('the single-case and the case-list texts cannot disagree: same two tests, $1 read as c.id', () => {
    const tests = (sql: string) => norm(sql).replace(/^.*? WHERE EXISTS/, 'EXISTS');
    expect(tests(CASES_SESSIONS_AUDIENCE_BATCH_SQL)).toBe(tests(CASE_SESSIONS_AUDIENCE_SQL).split('$1').join('c.id'));
  });

  it('CASE_MEMBER_SQL', () => {
    expect(norm(CASE_MEMBER_SQL)).toBe(norm(`SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2
 AND NOT public.et_case_access_ended($2, $1) LIMIT 1`));
  });
});
