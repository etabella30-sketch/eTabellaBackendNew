import { ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { IssueService, HIGHLIGHT_IDS_OWNED_SQL, DEF_ISSUES_IN_SESSION_CASE_SQL } from './issue.service';
import { FactService } from '../fact/fact.service';

/*
 * Task 31 fix round 4 (Low): et_realtime_update_default_h_issue writes nLID (the last-used issue) to the caller's marks
 * (RHighlights."nLID") and to their RSessionDetail row with no case test, even when cDefHIssues is empty. nLID must be an
 * issue of the named session's case (and of nCaseid when sent), or a case-less shared issue: the same rule and the same
 * look-up as cDefHIssues (DEF_ISSUES_IN_SESSION_CASE_SQL). 403 otherwise, 500 when the look-up fails; the SP is not
 * called. An absent or empty nLID (the SP's NULLIF) asks nothing.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const SES = '88888888-8888-4888-8888-888888888888';
const CASE = 'c1111111-1111-4111-8111-111111111111';
const I_CASE = '33333333-3333-4333-8333-333333333333';
const I_SHARED = '33333333-3333-4333-8333-333333333335'; // nCaseid NULL
const I_OTHER = '44444444-4444-4444-8444-444444444444'; // another case's issue

const ISSUES = [
  { nIid: I_CASE, nCaseid: CASE },
  { nIid: I_SHARED, nCaseid: null },
  { nIid: I_OTHER, nCaseid: 'c2222222-2222-4222-8222-222222222222' },
];

function build(fail = false) {
  const db = {
    executeRef: jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1 }]] }),
    rowQuery: jest.fn(async (sql: string, params: any[]) => {
      if (sql === HIGHLIGHT_IDS_OWNED_SQL) return { success: true, data: [{ n: new Set(params[0]).size }] };
      if (sql !== DEF_ISSUES_IN_SESSION_CASE_SQL) return { success: false, error: 'unknown query' };
      if (fail) return { success: false, error: 'boom' };
      const [ids, ses, named] = params as [string[], string, string | null];
      const sessionCase = ses === SES ? CASE : null;
      if (!sessionCase || (named !== null && named !== sessionCase)) return { success: true, data: [{ n: 0 }] };
      const n = ISSUES.filter((i) => ids.includes(i.nIid) && (i.nCaseid === sessionCase || i.nCaseid === null)).length;
      return { success: true, data: [{ n }] };
    }),
  };
  return { svc: new IssueService(db as any, {} as any, new FactService(db as any, {} as any)), db };
}

/** The preference path: no marks, no default issues, only the last-used issue. */
const body = (nLID: unknown, over: Record<string, unknown> = {}) =>
  ({ nSessionid: SES, nCaseid: CASE, jHids: [], cDefHIssues: [], nLID, ...over }) as any;
const issueCalls = (db: any) => db.rowQuery.mock.calls.filter((c: any[]) => c[0] === DEF_ISSUES_IN_SESSION_CASE_SQL);

describe('issue/updateHighlightIssueIds: nLID is an issue of the request\'s case (Task 31 fix round 4)', () => {
  let logSpy: jest.SpyInstance;
  beforeEach(() => { logSpy = jest.spyOn(console, 'log').mockImplementation(() => undefined); });
  afterEach(() => logSpy.mockRestore());

  it('nLID of the session\'s case (or a shared issue) is looked up, lower case, then the SP runs', async () => {
    for (const nLID of [I_CASE.toUpperCase(), I_SHARED]) {
      const { svc, db } = build();
      await svc.updateHighlightIssueIds(body(nLID), ME);
      expect(issueCalls(db)).toEqual([[DEF_ISSUES_IN_SESSION_CASE_SQL, [[nLID.toLowerCase()], SES, CASE]]]);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
    }
  });

  it('nLID and cDefHIssues go in one look-up, distinct', async () => {
    const { svc, db } = build();
    await svc.updateHighlightIssueIds(body(I_SHARED, { cDefHIssues: [{ nIid: I_CASE }, { nIid: I_SHARED }] }), ME);
    expect(issueCalls(db)).toEqual([[DEF_ISSUES_IN_SESSION_CASE_SQL, [[I_CASE, I_SHARED], SES, CASE]]]);
  });

  it('403 and no SP: nLID of another case, an unknown nLID, or a session not of the named case', async () => {
    for (const [nLID, over] of [
      [I_OTHER, {}],
      ['55555555-5555-4555-8555-555555555555', {}],
      [I_CASE, { nCaseid: 'c2222222-2222-4222-8222-222222222222' }],
    ] as const) {
      const { svc, db } = build();
      await expect(svc.updateHighlightIssueIds(body(nLID, over), ME)).rejects.toBeInstanceOf(ForbiddenException);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('403 without the look-up: a non-uuid nLID, or nLID without a session', async () => {
    for (const [nLID, over] of [['x', {}], [I_CASE, { nSessionid: undefined }]] as const) {
      const { svc, db } = build();
      await expect(svc.updateHighlightIssueIds(body(nLID, over), ME)).rejects.toBeInstanceOf(ForbiddenException);
      expect(issueCalls(db)).toHaveLength(0);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('an absent, null or empty nLID with no default issues asks nothing and runs the SP', async () => {
    for (const nLID of [undefined, null, '']) {
      const { svc, db } = build();
      await svc.updateHighlightIssueIds(body(nLID), ME);
      expect(issueCalls(db)).toHaveLength(0);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
    }
  });

  it('a failed look-up is 500 and the SP is not called', async () => {
    const { svc, db } = build(true);
    await expect(svc.updateHighlightIssueIds(body(I_CASE), ME)).rejects.toBeInstanceOf(InternalServerErrorException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });
});
