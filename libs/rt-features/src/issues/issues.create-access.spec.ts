import { Caller, DomainError, RowQuery } from '@app/api-kernel';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { ISSUES_SP, IssuesService } from './issues.service';
import { CALLER, CASE, CLAIM, happyScript, ISSUE, ME, scriptedExecutor } from './testing/conformance';

/*
 * Task 20: the insert branches of the shared issue / claim routes (POST issue/insertIssue, POST issue/insertCategory),
 * left unchanged by Task 19, and Addendum 14 for PUT issue/updateIssue. The SPs insert into whatever case the body names
 * (public.et_realtime_handle_issue_master 'I', public.et_realtime_handle_issue_category 'I'), and 'U' writes the body's
 * nCaseid / nICid as they are (NULL when absent). Now: the ids are required (invalid, before any look-up); the claim
 * (insertIssue) or the case (insertCategory) is resolved on the server (CASE_OBJECTS_ACCESS_SQL.claim / .case); the
 * Caller must be a platform admin or an active member of that case whose access has not ended (Task 19's change gate,
 * assertCanChange); the claim must be of the body's case and the case must exist, admins included; an edge caller's
 * case list is a ceiling on top. The HTTP twin is apps/realtime-server/src/controllers/issue/issue.create.access.spec.ts.
 */

const CASE_B = '88888888-8888-4888-8888-888888888888';
const CLAIM_B = '5bbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const STRANGER = 'd0000000-0000-4000-8000-00000000000d'; // active member of CASE_B only
const ENDED = 'e0000000-0000-4000-8000-00000000000e'; // active member of CASE whose access has ended
const BOTH = 'b0000000-0000-4000-8000-00000000000b'; // active member of CASE and of CASE_B

const OBJECTS: Record<'case' | 'issue' | 'claim', Record<string, string | null>> = {
  case: { [CASE]: CASE, [CASE_B]: CASE_B },
  issue: { [ISSUE]: CASE },
  claim: { [CLAIM]: CASE, [CLAIM_B]: CASE_B },
};
const TEAM = [
  { u: ME, c: CASE, ended: false },
  { u: ENDED, c: CASE, ended: true },
  { u: STRANGER, c: CASE_B, ended: false },
  { u: BOTH, c: CASE, ended: false },
  { u: BOTH, c: CASE_B, ended: false },
];

const as = (userId: string, more: Partial<Caller> = {}): Caller => ({ ...CALLER, userId, ...more });

function build(fail = false) {
  const { sp, calls } = scriptedExecutor(happyScript());
  const lookups: Array<[string, unknown, unknown]> = [];
  const rows: RowQuery = {
    async rows<R>(sql: string, params: readonly unknown[]): Promise<readonly R[]> {
      const kind = (['case', 'issue', 'claim'] as const).find((k) => CASE_OBJECTS_ACCESS_SQL[k] === sql);
      if (!kind) return [] as R[];
      lookups.push([kind, params[0], params[1]]);
      if (fail) throw new DomainError('upstream', 'Row query failed', { error: 'connect ECONNREFUSED 10.0.0.9:5432' });
      return (params[1] as string[]).map((id) => {
        const nCaseid = Object.prototype.hasOwnProperty.call(OBJECTS[kind], id) ? OBJECTS[kind][id] : null;
        const team = TEAM.find((t) => t.u === params[0] && t.c === nCaseid);
        return { nRefid: id, nCaseid, bAdmin: false, bMember: !!team, bEnded: !!team?.ended };
      }) as unknown as R[];
    },
  };
  return { svc: new IssuesService(sp, rows), calls, lookups };
}

async function refusal(promise: Promise<unknown>): Promise<[string, string]> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof DomainError) return [error.code, error.message];
    throw error;
  }
  throw new Error('the call was not refused');
}

const issue = (more: Record<string, unknown> = {}) => ({ nIid: null, cIName: 'Delay', cColor: '2a6fdb', nICid: CLAIM, nCaseid: CASE, ...more }) as any;
const claim = (more: Record<string, unknown> = {}) => ({ nICid: null, nCaseid: CASE, cCategory: 'Quantum', ...more }) as any;

describe('IssuesService: an issue or claim is added only to a case its Caller is an active member of (Task 20)', () => {
  it('insert: a stranger, an ended member and a claim of another case than the body\'s are refused; the SP is never called', async () => {
    const { svc, calls } = build();
    for (const [caller, body] of [
      [as(STRANGER), issue()], [as(ENDED), issue()], [as(BOTH), issue({ nCaseid: CASE_B })], [as(ME, { isPlatformAdmin: true }), issue({ nICid: CLAIM_B })],
    ] as const) {
      expect([caller.userId, await refusal(svc.insert(caller, body))]).toEqual([caller.userId, ['forbidden', 'You are not permitted to add an issue to this case']]);
    }
    expect(calls).toEqual([]);
  });

  it('insert / insertCategory: an active member inserts with the same SP arguments as before; the look-up reads the Caller', async () => {
    const { svc, calls, lookups } = build();
    await svc.insert(CALLER, issue({ nUserid: STRANGER, nMasterid: STRANGER }));
    await svc.insertCategory(CALLER, claim({ nUserid: STRANGER }));
    expect(calls).toEqual([
      { name: ISSUES_SP.issue, schema: undefined, params: { ...issue(), nUserid: ME, nMasterid: ME, cPermission: 'I' } },
      { name: ISSUES_SP.category, schema: undefined, params: { ...claim(), nUserid: ME, nMasterid: ME, cICtype: 'I' } },
    ]);
    expect(lookups).toEqual([['claim', ME, [CLAIM]], ['case', ME, [CASE]]]);
  });

  it('insertCategory: a stranger, an ended member and an unknown case are refused', async () => {
    const { svc, calls } = build();
    for (const [caller, body] of [[as(STRANGER), claim()], [as(ENDED), claim()], [as(ME, { isPlatformAdmin: true }), claim({ nCaseid: '7fffffff-ffff-4fff-8fff-ffffffffffff' })]] as const) {
      expect([caller.userId, await refusal(svc.insertCategory(caller, body))]).toEqual([caller.userId, ['forbidden', 'You are not permitted to add a claim to this case']]);
    }
    expect(calls).toEqual([]);
  });

  it('an edge caller stays inside its case list, a member of both cases included', async () => {
    const { svc, calls } = build();
    const edge = as(BOTH, { family: 'edge-online', caseScope: [CASE_B] });
    expect(await refusal(svc.insert(edge, issue()))).toEqual(['forbidden', 'You are not permitted to add an issue to this case']);
    expect(await refusal(svc.insertCategory(edge, claim()))).toEqual(['forbidden', 'You are not permitted to add a claim to this case']);
    await svc.insert(edge, issue({ nCaseid: CASE_B, nICid: CLAIM_B }));
    await svc.insertCategory(edge, claim({ nCaseid: CASE_B }));
    expect(calls.map((c) => [c.name, c.params.nCaseid])).toEqual([[ISSUES_SP.issue, CASE_B], [ISSUES_SP.category, CASE_B]]);
  });

  it('answers invalid for a missing or nil case / claim id before any look-up (insert, insertCategory, and update: Addendum 14); a failed look-up is unavailable', async () => {
    const { svc, calls, lookups } = build();
    const NIL = '00000000-0000-0000-0000-000000000000';
    for (const nCaseid of [undefined, null, NIL]) {
      expect(await refusal(svc.insert(CALLER, issue({ nCaseid })))).toEqual(['invalid', 'A case id is required']);
      expect(await refusal(svc.insertCategory(CALLER, claim({ nCaseid })))).toEqual(['invalid', 'A case id is required']);
      expect(await refusal(svc.update(CALLER, issue({ nIid: ISSUE, nCaseid })))).toEqual(['invalid', 'A case id is required']);
    }
    for (const nICid of [undefined, null, NIL]) {
      expect(await refusal(svc.insert(CALLER, issue({ nICid })))).toEqual(['invalid', 'A claim id is required']);
      expect(await refusal(svc.update(CALLER, issue({ nIid: ISSUE, nICid })))).toEqual(['invalid', 'A claim id is required']);
    }
    expect(lookups).toEqual([]);
    const broken = build(true);
    expect(await refusal(broken.svc.insert(CALLER, issue()))).toEqual(['unavailable', 'Could not check access to this case']);
    expect(await refusal(broken.svc.insertCategory(CALLER, claim()))).toEqual(['unavailable', 'Could not check access to this case']);
    expect([...calls, ...broken.calls]).toEqual([]);
  });
});
