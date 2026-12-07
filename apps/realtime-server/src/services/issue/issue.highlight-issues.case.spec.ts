import { ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { IssueService, HIGHLIGHT_IDS_OWNED_SQL, DEF_ISSUES_IN_SESSION_CASE_SQL } from './issue.service';
import { FactService } from '../fact/fact.service';

/*
 * Task 31 fix round 3 (re-review out of scope 2): et_realtime_update_default_h_issue stores cDefHIssues on the caller's
 * RSessionDetail row and maps every jHids mark to each nIid (RHighlightMapid) with no case test. Before the SP every
 * cDefHIssues[*].nIid must be an issue of the case of the named session (and of nCaseid when sent), or a case-less shared
 * issue (the rule ISSUES_IN_CASE_SQL already uses for Marks): 403 otherwise, and the SP is not called. Malformed items,
 * or issues without a session, are 403 without the look-up; a failed look-up is 500. An empty list needs no look-up.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const SES = '88888888-8888-4888-8888-888888888888';
const CASE = 'c1111111-1111-4111-8111-111111111111';
const I_CASE = '33333333-3333-4333-8333-333333333333';
const I_CASE_2 = '33333333-3333-4333-8333-333333333334';
const I_SHARED = '33333333-3333-4333-8333-333333333335'; // nCaseid NULL
const I_OTHER = '44444444-4444-4444-8444-444444444444'; // another case's issue

const ISSUES = [
  { nIid: I_CASE, nCaseid: CASE },
  { nIid: I_CASE_2, nCaseid: CASE },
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
      // SES is a session of CASE.
      const sessionCase = ses === SES ? CASE : null;
      if (!sessionCase || (named !== null && named !== sessionCase)) return { success: true, data: [{ n: 0 }] };
      const n = ISSUES.filter((i) => ids.includes(i.nIid) && (i.nCaseid === sessionCase || i.nCaseid === null)).length;
      return { success: true, data: [{ n }] };
    }),
  };
  return { svc: new IssueService(db as any, {} as any, new FactService(db as any, {} as any)), db };
}

const body = (cDefHIssues: any, over: Record<string, unknown> = {}) =>
  ({ nSessionid: SES, nCaseid: CASE, jHids: [], cDefHIssues, nLID: I_CASE, ...over }) as any;
const issueCalls = (db: any) => db.rowQuery.mock.calls.filter((c: any[]) => c[0] === DEF_ISSUES_IN_SESSION_CASE_SQL);

describe('issue/updateHighlightIssueIds: every cDefHIssues issue is of the request\'s case (Task 31 fix round 3, OOS2)', () => {
  let logSpy: jest.SpyInstance;
  beforeEach(() => { logSpy = jest.spyOn(console, 'log').mockImplementation(() => undefined); });
  afterEach(() => logSpy.mockRestore());

  it('the text ties each issue to the named session\'s case (and to nCaseid when sent), case-less shared issues allowed', () => {
    const t = DEF_ISSUES_IN_SESSION_CASE_SQL.replace(/\s+/g, ' ');
    expect(t).toContain('i."nIid" = ANY($1::uuid[])');
    expect(t).toContain('r."nSesid" = $2::uuid');
    expect(t).toContain('($3::uuid IS NULL OR r."nCaseid" = $3::uuid)');
    expect(t).toContain('(i."nCaseid" = r."nCaseid" OR i."nCaseid" IS NULL)');
  });

  it('issues of the case (and a shared one): checked first, distinct and lower case, then the SP runs', async () => {
    const { svc, db } = build();
    await svc.updateHighlightIssueIds(body([{ nIid: I_CASE }, { nIid: I_CASE_2.toUpperCase() }, { nIid: I_CASE }, { nIid: I_SHARED }]), ME);
    expect(issueCalls(db)).toEqual([[DEF_ISSUES_IN_SESSION_CASE_SQL, [[I_CASE, I_CASE_2, I_SHARED], SES, CASE]]]);
    expect(db.executeRef).toHaveBeenCalledTimes(1);
  });

  it('an empty list (or none) asks nothing and runs the SP as before', async () => {
    for (const list of [[], undefined]) {
      const { svc, db } = build();
      // No nLID either: since fix round 4 a sent nLID is looked up (issue.highlight-nlid.case.spec.ts).
      await svc.updateHighlightIssueIds(body(list, { nLID: null }), ME);
      expect(issueCalls(db)).toHaveLength(0);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
    }
  });

  it.each([
    ['an issue of another case', [{ nIid: I_CASE }, { nIid: I_OTHER }], {}],
    ['an unknown issue', [{ nIid: '55555555-5555-4555-8555-555555555555' }], {}],
    ['a session that is not of the named case', [{ nIid: I_CASE }], { nCaseid: 'c2222222-2222-4222-8222-222222222222' }],
    ['an unknown session', [{ nIid: I_CASE }], { nSessionid: '99999999-9999-4999-8999-999999999999' }],
  ])('403 and no SP: %s', async (_n, list, over) => {
    const { svc, db } = build();
    await expect(svc.updateHighlightIssueIds(body(list, over), ME)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it.each([
    ['a non-uuid nIid', [{ nIid: 'x' }], {}],
    ['an item that is not an object', ['33333333-3333-4333-8333-333333333333'], {}],
    ['no session', [{ nIid: I_CASE }], { nSessionid: undefined }],
  ])('403 without the look-up: %s', async (_n, list, over) => {
    const { svc, db } = build();
    await expect(svc.updateHighlightIssueIds(body(list, over), ME)).rejects.toBeInstanceOf(ForbiddenException);
    expect(issueCalls(db)).toHaveLength(0);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a failed look-up is 500 and the SP is not called', async () => {
    const { svc, db } = build(true);
    await expect(svc.updateHighlightIssueIds(body([{ nIid: I_CASE }]), ME)).rejects.toBeInstanceOf(InternalServerErrorException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });
});
