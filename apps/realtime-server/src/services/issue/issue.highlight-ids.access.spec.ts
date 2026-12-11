import { ForbiddenException } from '@nestjs/common';
import { IssueService, HIGHLIGHT_IDS_OWNED_SQL, DEF_ISSUES_IN_SESSION_CASE_SQL } from './issue.service';
import { FactService } from '../fact/fact.service';

/*
 * Task 31 fix round 2 (B, re-review N1): issue/updateHighlightIssueIds hands jHids to
 * et_realtime_update_default_h_issue, which rewrites RHighlightMapid and RHighlights."nLID" for those ids with no owner or
 * session test. Before the SP, every nHid in jHids must be a mark of the caller ON the named session (nSessionid), for
 * every caller (no admin bypass). A foreign, unknown or other-session id, a malformed id, or a missing session gives 403
 * and the SP is not called. An empty jHids is the preference path (the caller's own RSessionDetail row) and is unchanged.
 * The database is a stand-in that answers HIGHLIGHT_IDS_OWNED_SQL from the marks below.
 */

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const SES = '88888888-8888-4888-8888-888888888888';
const SES2 = '88888888-8888-4888-8888-888888888889';
const H_MINE = 'aaaaaaaa-0000-4000-8000-000000000001';
const H_MINE_2 = 'aaaaaaaa-0000-4000-8000-000000000002';
const H_FOREIGN = 'aaaaaaaa-0000-4000-8000-000000000003'; // OTHER's mark on SES
const H_OTHER_SES = 'aaaaaaaa-0000-4000-8000-000000000004'; // ME's mark on SES2
const H_UNKNOWN = 'aaaaaaaa-0000-4000-8000-000000000009';
const IID = '33333333-3333-4333-8333-333333333333';

const MARKS = [
  { nHid: H_MINE, nUserid: ME, nSessionId: SES },
  { nHid: H_MINE_2, nUserid: ME, nSessionId: SES },
  { nHid: H_FOREIGN, nUserid: OTHER, nSessionId: SES },
  { nHid: H_OTHER_SES, nUserid: ME, nSessionId: SES2 },
];

function build(fail = false) {
  const db = {
    executeRef: jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1 }]] }),
    rowQuery: jest.fn(async (sql: string, params: any[]) => {
      if (fail) return { success: false, error: 'boom' };
      // Task 31 fix round 3 (OOS2): IID is an issue of the session's case.
      if (sql === DEF_ISSUES_IN_SESSION_CASE_SQL) return { success: true, data: [{ n: new Set(params[0]).size }] };
      if (sql !== HIGHLIGHT_IDS_OWNED_SQL) return { success: false, error: 'unknown query' };
      const [ids, user, ses] = params as [string[], string, string];
      const n = new Set(MARKS.filter((m) => ids.includes(m.nHid) && m.nUserid === user && m.nSessionId === ses).map((m) => m.nHid)).size;
      return { success: true, data: [{ n }] };
    }),
  };
  return { svc: new IssueService(db as any, {} as any, new FactService(db as any, {} as any)), db };
}

const body = (jHids: any[], nSessionid: any = SES) => ({ nSessionid, nCaseid: 'c1111111-1111-4111-8111-111111111111', jHids, cDefHIssues: [{ nIid: IID }], nLID: IID }) as any;

describe('issue/updateHighlightIssueIds: every jHids id is the caller\'s own mark on the named session (Task 31 fix round 2, B)', () => {
  let logSpy: jest.SpyInstance;
  beforeEach(() => { logSpy = jest.spyOn(console, 'log').mockImplementation(() => undefined); });
  afterEach(() => logSpy.mockRestore());

  it('own marks on the session: checked first, then the SP runs', async () => {
    const { svc, db } = build();
    await svc.updateHighlightIssueIds(body([H_MINE, H_MINE_2]), ME);
    expect(db.rowQuery).toHaveBeenCalledWith(HIGHLIGHT_IDS_OWNED_SQL, [[H_MINE, H_MINE_2], ME, SES]);
    expect(db.executeRef).toHaveBeenCalledTimes(1);
    expect(db.rowQuery.mock.invocationCallOrder[0]).toBeLessThan(db.executeRef.mock.invocationCallOrder[0]);
  });

  it('a repeated own id counts once (served)', async () => {
    const { svc, db } = build();
    await svc.updateHighlightIssueIds(body([H_MINE, H_MINE.toUpperCase()]), ME);
    expect(db.executeRef).toHaveBeenCalledTimes(1);
  });

  it.each([
    ['another person\'s mark on the session', [H_MINE, H_FOREIGN]],
    ['an unknown id', [H_UNKNOWN]],
    ['the caller\'s own mark on ANOTHER session', [H_MINE, H_OTHER_SES]],
  ])('%s: 403 and the SP is not called', async (_name, ids) => {
    const { svc, db } = build();
    await expect(svc.updateHighlightIssueIds(body(ids), ME)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it.each([
    ['a malformed id', [H_MINE, 'not-a-uuid'], SES],
    ['a non-string id', [H_MINE, 5], SES],
    ['no session named', [H_MINE], null],
    ['a malformed session', [H_MINE], 'x'],
  ])('%s: 403 before any query, the SP is not called', async (_name, ids, ses) => {
    const { svc, db } = build();
    await expect(svc.updateHighlightIssueIds(body(ids as any[], ses), ME)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a failed look-up refuses (fail closed)', async () => {
    const { svc, db } = build(true);
    await expect(svc.updateHighlightIssueIds(body([H_MINE]), ME)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('another caller asking for MY marks is refused (no owner bypass)', async () => {
    const { svc, db } = build();
    await expect(svc.updateHighlightIssueIds(body([H_MINE]), OTHER)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('an empty jHids (the preference path) runs the SP with no look-up, as before', async () => {
    const { svc, db } = build();
    await svc.updateHighlightIssueIds(body([]), ME);
    // No mark look-up (round 3 OOS2 adds the cDefHIssues case check: issue.highlight-issues.case.spec.ts).
    expect(db.rowQuery.mock.calls.filter((c) => c[0] === HIGHLIGHT_IDS_OWNED_SQL)).toHaveLength(0);
    expect(db.executeRef).toHaveBeenCalledTimes(1);
  });

  it('the look-up text tests owner, session and id', () => {
    const t = HIGHLIGHT_IDS_OWNED_SQL.replace(/\s+/g, ' ');
    expect(t).toContain('FROM "RHighlights" h');
    expect(t).toContain('h."nHid" = ANY($1::uuid[])');
    expect(t).toContain('h."nUserid" = $2::uuid');
    expect(t).toContain('h."nSessionId" = $3::uuid');
  });
});
