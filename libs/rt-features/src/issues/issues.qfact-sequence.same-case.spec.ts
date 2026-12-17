import 'reflect-metadata';
import { plainToInstance } from 'class-transformer';
import { validateSync } from 'class-validator';
import { Caller, DomainError, RowQuery, SHARED_VALIDATION, SpOutcome } from '@app/api-kernel';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { ISSUES_CHANGE_TEXT, ISSUES_FAILED, ISSUES_SP, IssuesService } from './issues.service';
import { QFactClaimSequenceBody, QFactSequenceBody } from './dto/issues.dto';
import { CALLER, CASE, CLAIM, failed, happyScript, ISSUE, ME, ok, scriptedExecutor } from './testing/conformance';

/**
 * Finding S3 (Reader card, owner 2026-12-11: same-case check + fixed text). POST issue/qfact/sequence and
 * issue/qfact/claim/sequence store the caller's own QFact order rows (RUserQFactPref / RUserQFactClaimPref). Before:
 * only the body's case was checked, so the lists could name issues or claims of any case, a malformed id reached the
 * SP, and the SP's own error text (SQLERRM: table names, an issue-id existence oracle) went back to the browser.
 * Now: every id must be a UUID (400) and an issue or claim of the body's case (403, admins too: a data rule, not a
 * permission), before the SP runs; a failure answers a fixed sentence only.
 */
const CASE_B = '99999999-9999-4999-8999-999999999999';
const ISSUE_2 = '88888888-8888-4888-8888-888888888888';
const FOREIGN_ISSUE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const FOREIGN_CLAIM = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const MISSING = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const ADMIN: Caller = Object.freeze({ ...CALLER, isPlatformAdmin: true });

/** Postgres's answer to CASE_OBJECTS_ACCESS_SQL.issue / .claim: the case of each id asked (null: no such object). */
const CASE_OF: Record<string, string | null> = {
  [ISSUE]: CASE, [ISSUE_2]: CASE, [CLAIM]: CASE, [FOREIGN_ISSUE]: CASE_B, [FOREIGN_CLAIM]: CASE_B, [MISSING]: null,
};

function build(script: Record<string, SpOutcome<any>> = happyScript(), lookUpFails = false) {
  const { sp, calls } = scriptedExecutor(script);
  const queries: Array<{ sql: string; params: readonly unknown[] }> = [];
  const rows: RowQuery = {
    async rows<R>(sql: string, params: readonly unknown[]): Promise<readonly R[]> {
      queries.push({ sql, params });
      if (lookUpFails) throw new Error('db down');
      if (sql !== CASE_OBJECTS_ACCESS_SQL.issue && sql !== CASE_OBJECTS_ACCESS_SQL.claim) throw new Error(`unexpected sql: ${sql}`);
      return (params[1] as string[]).map((id) => ({ nRefid: id, nCaseid: CASE_OF[id] ?? null, bAdmin: false, bMember: true, bEnded: false })) as unknown as R[];
    },
  };
  return { svc: new IssuesService(sp, rows), calls, queries };
}

const issues = (...ids: string[]) => ids.map((nIid, i) => ({ nIid, nQFactSequence: i, bVisible: true }));
const claims = (...ids: string[]) => ids.map((nICid, i) => ({ nICid, nQFactSequence: i }));

async function refusal(promise: Promise<unknown>): Promise<DomainError> {
  try {
    await promise;
  } catch (error) {
    return error as DomainError;
  }
  throw new Error('expected a refusal');
}

describe('issue/qfact/sequence: same-case check and fixed failure text (finding S3)', () => {
  it('issues of the body case: one look-up of the unique lower-case ids, then the SP for the caller with the list as sent', async () => {
    const { svc, calls, queries } = build();
    const jIssues = [...issues(ISSUE, ISSUE_2), { nIid: ISSUE.toUpperCase(), nQFactSequence: 2, bVisible: false }];
    await expect(svc.qfactSequence(CALLER, { nCaseid: CASE.toUpperCase(), jIssues, nUserid: 'forged-by-client' })).resolves.toEqual([{ msg: 1, value: 'Done' }]);
    expect(queries).toEqual([{ sql: CASE_OBJECTS_ACCESS_SQL.issue, params: [ME, [ISSUE, ISSUE_2]] }]);
    expect(calls).toHaveLength(1);
    expect(calls[0].name).toBe(ISSUES_SP.qfactSequence);
    expect(calls[0].params.jIssues).toEqual(jIssues);
    expect(calls[0].params.nUserid).toBe(ME);
  });

  it('refuses (403) a list naming an issue of another case, and writes nothing', async () => {
    const { svc, calls } = build();
    const error = await refusal(svc.qfactSequence(CALLER, { nCaseid: CASE, jIssues: issues(ISSUE, FOREIGN_ISSUE) }));
    expect(error).toBeInstanceOf(DomainError);
    expect(error.code).toBe('forbidden');
    expect(error.message).toBe(ISSUES_CHANGE_TEXT.qfactIssuesRefused);
    expect(calls).toEqual([]);
  });

  it('refuses an id that is no issue at all, and a platform admin is held to the same case rule', async () => {
    const { svc, calls } = build();
    expect((await refusal(svc.qfactSequence(CALLER, { nCaseid: CASE, jIssues: issues(MISSING) }))).code).toBe('forbidden');
    expect((await refusal(svc.qfactSequence(ADMIN, { nCaseid: CASE, jIssues: issues(FOREIGN_ISSUE) }))).code).toBe('forbidden');
    expect(calls).toEqual([]);
  });

  it('refuses (400) a malformed issue id or case id before any look-up', async () => {
    const { svc, calls, queries } = build();
    const badId = await refusal(svc.qfactSequence(CALLER, { nCaseid: CASE, jIssues: [{ nIid: "x' OR 1=1 --", nQFactSequence: 0, bVisible: true }] }));
    expect(badId.code).toBe('invalid');
    expect(badId.message).toBe(ISSUES_CHANGE_TEXT.qfactIssueIdRequired);
    const badCase = await refusal(svc.qfactSequence(CALLER, { nCaseid: 'nope', jIssues: issues(ISSUE) }));
    expect(badCase.code).toBe('invalid');
    expect(badCase.message).toBe(ISSUES_CHANGE_TEXT.caseRequired);
    expect(queries).toEqual([]);
    expect(calls).toEqual([]);
  });

  it('an empty list needs no look-up and keeps today\'s answer', async () => {
    const { svc, calls, queries } = build();
    await expect(svc.qfactSequence(CALLER, { nCaseid: CASE, jIssues: [] })).resolves.toEqual([{ msg: 1, value: 'Done' }]);
    expect(queries).toEqual([]);
    expect(calls).toHaveLength(1);
  });

  it('a failed look-up is 503 with the fixed text, and writes nothing', async () => {
    const { svc, calls } = build(happyScript(), true);
    const error = await refusal(svc.qfactSequence(CALLER, { nCaseid: CASE, jIssues: issues(ISSUE) }));
    expect(error.code).toBe('unavailable');
    expect(error.message).toBe(ISSUES_CHANGE_TEXT.checkFailed);
    expect(calls).toEqual([]);
  });

  it('the SP\'s own error row (SQLERRM) answers the fixed sentence only', async () => {
    const sqlerrm = 'insert or update on table "RUserQFactPref" violates foreign key constraint "RUserQFactPref_nIid_fkey"';
    const { svc } = build({ ...happyScript(), [ISSUES_SP.qfactSequence]: ok([{ msg: -1, value: sqlerrm }]) });
    const answer = await svc.qfactSequence(CALLER, { nCaseid: CASE, jIssues: issues(ISSUE) });
    expect(answer).toEqual([{ msg: -1, value: ISSUES_FAILED.qfactSequence }]);
    expect(JSON.stringify(answer)).not.toContain('RUserQFactPref');
  });

  it('a failed SP call answers the fixed sentence with no error text', async () => {
    const { svc } = build({ ...happyScript(), [ISSUES_SP.qfactSequence]: failed('relation "RUserQFactPref" does not exist') });
    await expect(svc.qfactSequence(CALLER, { nCaseid: CASE, jIssues: issues(ISSUE) })).resolves.toEqual({ msg: -1, value: ISSUES_FAILED.qfactSequence });
  });
});

describe('issue/qfact/claim/sequence: same-case check and fixed failure text (finding S3)', () => {
  it('claims of the body case reach the SP for the caller; the look-up is the claim one', async () => {
    const { svc, calls, queries } = build();
    await expect(svc.qfactClaimSequence(CALLER, { nCaseid: CASE, jClaims: claims(CLAIM) })).resolves.toEqual([{ msg: 1, value: 'Done' }]);
    expect(queries).toEqual([{ sql: CASE_OBJECTS_ACCESS_SQL.claim, params: [ME, [CLAIM]] }]);
    expect(calls.map((c) => [c.name, c.params.nUserid])).toEqual([[ISSUES_SP.qfactClaimSequence, ME]]);
  });

  it('refuses (403) a claim of another case or no claim at all, and writes nothing', async () => {
    const { svc, calls } = build();
    const error = await refusal(svc.qfactClaimSequence(CALLER, { nCaseid: CASE, jClaims: claims(CLAIM, FOREIGN_CLAIM) }));
    expect(error.code).toBe('forbidden');
    expect(error.message).toBe(ISSUES_CHANGE_TEXT.qfactClaimsRefused);
    expect((await refusal(svc.qfactClaimSequence(CALLER, { nCaseid: CASE, jClaims: claims(MISSING) }))).code).toBe('forbidden');
    expect(calls).toEqual([]);
  });

  it('refuses (400) a malformed claim id before any look-up', async () => {
    const { svc, calls, queries } = build();
    const error = await refusal(svc.qfactClaimSequence(CALLER, { nCaseid: CASE, jClaims: [{ nICid: '0', nQFactSequence: 0 }] }));
    expect(error.code).toBe('invalid');
    expect(error.message).toBe(ISSUES_CHANGE_TEXT.qfactClaimIdRequired);
    expect(queries).toEqual([]);
    expect(calls).toEqual([]);
  });

  it('the SP\'s own error row and a failed call answer the fixed sentence only', async () => {
    const own = build({ ...happyScript(), [ISSUES_SP.qfactClaimSequence]: ok([{ msg: -1, value: 'invalid input syntax for type integer: "1.5"' }]) });
    await expect(own.svc.qfactClaimSequence(CALLER, { nCaseid: CASE, jClaims: claims(CLAIM) })).resolves.toEqual([{ msg: -1, value: ISSUES_FAILED.qfactClaimSequence }]);
    const down = build({ ...happyScript(), [ISSUES_SP.qfactClaimSequence]: failed('boom') });
    await expect(down.svc.qfactClaimSequence(CALLER, { nCaseid: CASE, jClaims: claims(CLAIM) })).resolves.toEqual({ msg: -1, value: ISSUES_FAILED.qfactClaimSequence });
  });
});

describe('QFact sequence bodies: the ids are required UUIDs (finding S3)', () => {
  const opts = { whitelist: SHARED_VALIDATION.whitelist, forbidNonWhitelisted: SHARED_VALIDATION.forbidNonWhitelisted };
  const issueErrors = (nIid: unknown) => validateSync(plainToInstance(QFactSequenceBody, { nCaseid: CASE, jIssues: [{ nIid, nQFactSequence: 0, bVisible: true }] }), opts);
  const claimErrors = (nICid: unknown) => validateSync(plainToInstance(QFactClaimSequenceBody, { nCaseid: CASE, jClaims: [{ nICid, nQFactSequence: 0 }] }), opts);

  it('accepts a UUID', () => {
    expect(issueErrors(ISSUE)).toEqual([]);
    expect(claimErrors(CLAIM)).toEqual([]);
  });

  it.each([['not-a-uuid'], [''], ['0'], [null], [undefined], [42]])('refuses %p', (id) => {
    expect(issueErrors(id).length).toBeGreaterThan(0);
    expect(claimErrors(id).length).toBeGreaterThan(0);
  });
});
