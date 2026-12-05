import { SessionController } from '../../controllers/session/session.controller';
import { TranscriptController } from '../../controllers/transcript/transcript.controller';
import { SessionService } from './session.service';
import { isActiveOnlyRule, sessionRuleRowQuery, SessionRuleWorld } from './session-rule-world-spec';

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

const WORLD: SessionRuleWorld = {
  sessions: { [S1]: { nCaseid: CASE }, [S2]: { nCaseid: CASE }, [S_OTHER]: { nCaseid: OTHER_CASE } },
  team: [
    { nUserid: ACTIVE, nCaseid: CASE, cStatus: 'A' },
    { nUserid: INACTIVE, nCaseid: CASE, cStatus: 'I' },
    { nUserid: INACTIVE_ASSIGNED, nCaseid: CASE, cStatus: 'I' },
    { nUserid: ENDED, nCaseid: CASE, cStatus: 'A' },
  ],
  assigned: [{ nUserid: INACTIVE_ASSIGNED, nSesid: S2 }],
  ended: [{ nUserid: ENDED, nCaseid: CASE }],
};

const user = (userId: string, isAdmin = false) => ({ userId, isAdmin });
const req = (u: any) => ({ user: u }) as any;

describe('F1 sessions-by-case: session/getSessionsByCaseId, transcript/session_combo, session/getSessionsByCaseIds', () => {
  const SESSION_ROWS = [{ nSesid: S1, cName: 'secret 1', nCaseid: CASE }, { nSesid: S2, cName: 'secret 2', nCaseid: CASE }];

  function build() {
    const db = {
      rowQuery: sessionRuleRowQuery(WORLD),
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

  it('an inactive team member WHO IS ASSIGNED to a session of the case is served as before', async () => {
    const { db, sessions, transcripts, transcriptSvc } = build();
    expect(await sessions.getSessionByCaseId({ nCaseid: CASE } as any, req(user(INACTIVE_ASSIGNED)))).toEqual(SESSION_ROWS);
    expect(await transcripts.sessionCombo({ nCaseid: CASE } as any, req(user(INACTIVE_ASSIGNED)))).toEqual([{ nSesid: S1, cName: 'secret combo' }]);
    expect(await sessions.getSessionsByCaseIds({ nCaseids: [CASE, OTHER_CASE] } as any, req(user(INACTIVE_ASSIGNED)))).toEqual(SESSION_ROWS);
    expect(db.executeRef.mock.calls).toEqual([
      ['realtime_combo_sessionlist', { nCaseid: CASE }],
      ['realtime_combo_sessionlist_bycases', { nCaseids: [CASE] }],
    ]);
    expect(transcriptSvc.sessionCombo).toHaveBeenCalledTimes(1);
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
