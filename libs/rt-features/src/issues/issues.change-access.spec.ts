import { Caller, DomainError, RowQuery } from '@app/api-kernel';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { ISSUES_SP, IssuesService } from './issues.service';
import { CALLER, CASE, CLAIM, happyScript, ISSUE, MATE, ME, scriptedExecutor } from './testing/conformance';

/*
 * Task 19: IssuesService's deletes (DELETE issue/deleteIssue, issue/delete/multi/issue) and the claim update
 * (PUT issue/updateClaimDetail) act on the ids they are given whatever case those are in
 * (realtime.et_realtime_handle_issue_delete SD / MD, realtime.et_realtime_handle_update_claim). Before any SP the
 * service resolves each object's case on the server (CASE_OBJECTS_ACCESS_SQL.issue / .claim) and refuses unless the
 * Caller (never a body id) is a platform admin or an active member (TeamRelation cStatus 'A') of every one of those
 * cases, whose access has not ended; an edge caller's case list is a ceiling on top. The minimum rule of the plan:
 * no guarded write route for issues or claims exists to copy (the list SP's edit / delete flags are not enforced by
 * any write path). DomainError codes: invalid (400), forbidden (403), unavailable (503: the look-up failed).
 */

const CASE_B = '88888888-8888-4888-8888-888888888888';
const ISSUE_2 = '61111111-1111-4111-8111-111111111111'; // a second issue of CASE
const ISSUE_B = '99999999-9999-4999-8999-999999999999'; // an issue of CASE_B
const ISSUE_NONE = '9aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; // an issue whose case resolves to nothing
const ISSUE_UNKNOWN = '9bbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const CLAIM_B = '5bbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const STRANGER = 'd0000000-0000-4000-8000-00000000000d'; // active member of CASE_B only
const ENDED = 'e0000000-0000-4000-8000-00000000000e'; // active member of CASE whose access has ended
const INACTIVE = 'f0000000-0000-4000-8000-00000000000f'; // on CASE's team, cStatus 'I'
const ADMIN = 'a0000000-0000-4000-8000-00000000000a'; // UserMaster.isAdmin, on no team

const OBJECTS: Record<'issue' | 'claim', Record<string, string | null>> = {
  issue: { [ISSUE]: CASE, [ISSUE_2]: CASE, [ISSUE_B]: CASE_B, [ISSUE_NONE]: null },
  claim: { [CLAIM]: CASE, [CLAIM_B]: CASE_B },
};
const TEAM = [
  { u: ME, c: CASE, status: 'A', ended: false },
  { u: MATE, c: CASE, status: 'A', ended: false },
  { u: ENDED, c: CASE, status: 'A', ended: true },
  { u: INACTIVE, c: CASE, status: 'I', ended: false },
  { u: STRANGER, c: CASE_B, status: 'A', ended: false },
];

const as = (userId: string, more: Partial<Caller> = {}): Caller => ({ ...CALLER, userId, ...more });

function build(fail = false) {
  const { sp, calls } = scriptedExecutor(happyScript());
  const lookups: Array<[string, unknown, unknown]> = [];
  const rows: RowQuery = {
    async rows<R>(sql: string, params: readonly unknown[]): Promise<readonly R[]> {
      const kind = (['issue', 'claim'] as const).find((k) => CASE_OBJECTS_ACCESS_SQL[k] === sql);
      if (!kind) return [] as R[]; // the Unassigned-yellow colour read
      lookups.push([kind, params[0], params[1]]);
      // What PgRowQuery throws when the database fails: the driver text rides in the detail, never in the answer.
      if (fail) throw new DomainError('upstream', 'Row query failed', { error: 'connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table' });
      const user = params[0] as string;
      return (params[1] as string[]).map((id) => {
        const nCaseid = Object.prototype.hasOwnProperty.call(OBJECTS[kind], id) ? OBJECTS[kind][id] : null;
        const team = TEAM.find((t) => t.u === user && t.c === nCaseid);
        return { nRefid: id, nCaseid, bAdmin: user === ADMIN, bMember: !!nCaseid && team?.status === 'A', bEnded: !!nCaseid && !!team?.ended };
      }) as unknown as R[];
    },
  };
  return { svc: new IssuesService(sp, rows), calls, lookups };
}

/** The DomainError a call rejects with, as [code, message]. */
async function refusal(promise: Promise<unknown>): Promise<[string, string]> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof DomainError) return [error.code, error.message];
    throw error;
  }
  throw new Error('the call was not refused');
}

describe('IssuesService: an issue or claim is deleted / changed only by a member of its case (Task 19)', () => {
  it('deleteIssue: refuses a member of another case, an inactive team row, an unknown issue and an issue with no case; nothing is deleted', async () => {
    const { svc, calls } = build();
    for (const [user, nIid] of [[STRANGER, ISSUE], [INACTIVE, ISSUE], [ME, ISSUE_B], [ME, ISSUE_UNKNOWN], [ME, ISSUE_NONE]]) {
      expect([user, nIid, await refusal(svc.remove(as(user), { nIid }))])
        .toEqual([user, nIid, ['forbidden', 'You are not permitted to delete this issue']]);
    }
    expect(calls).toEqual([]);
  });

  it('deleteIssue / delete/multi/issue: an active member of the case deletes, with the same SP arguments as before', async () => {
    const { svc, calls, lookups } = build();
    await svc.remove(CALLER, { nIid: ISSUE });
    await svc.removeMany(CALLER, { jIids: [ISSUE, ISSUE_2] });
    expect(calls).toEqual([
      { name: ISSUES_SP.remove, schema: 'realtime', params: { nIid: ISSUE, nUserid: ME, nMasterid: ME, cPermission: 'SD' } },
      { name: ISSUES_SP.remove, schema: 'realtime', params: { jIids: [ISSUE, ISSUE_2], nUserid: ME, nMasterid: ME, cPermission: 'MD' } },
    ]);
    expect(lookups).toEqual([['issue', ME, [ISSUE]], ['issue', ME, [ISSUE, ISSUE_2]]]);
  });

  it('refuses an ended member (the access limit, always on here as in realtime-server\'s CASE_MEMBER_SQL)', async () => {
    const { svc, calls } = build();
    expect(await refusal(svc.remove(as(ENDED), { nIid: ISSUE }))).toEqual(['forbidden', 'You are not permitted to delete this issue']);
    expect(await refusal(svc.removeMany(as(ENDED), { jIids: [ISSUE] }))).toEqual(['forbidden', 'You are not permitted to delete these issues']);
    expect(calls).toEqual([]);
  });

  it('a platform admin (the Caller\'s flag) deletes on any case; the database flag alone does not make an edge caller one', async () => {
    const { svc, calls } = build();
    await svc.remove(as(ADMIN, { isPlatformAdmin: true }), { nIid: ISSUE_B });
    await svc.removeMany(as(ADMIN, { isPlatformAdmin: true }), { jIids: [ISSUE, ISSUE_B] });
    expect(calls.map((c) => [c.params.cPermission, c.params.nMasterid])).toEqual([['SD', ADMIN], ['MD', ADMIN]]);
    const edge = as(ADMIN, { family: 'edge-online', isPlatformAdmin: false, caseScope: [CASE_B] });
    expect(await refusal(svc.remove(edge, { nIid: ISSUE_B }))).toEqual(['forbidden', 'You are not permitted to delete this issue']);
    expect(calls).toHaveLength(2);
  });

  it('answers invalid for a malformed, nil or missing id and for an empty, oversized or malformed list, and looks nothing up', async () => {
    const { svc, calls, lookups } = build();
    for (const nIid of ['not-a-uuid', '00000000-0000-0000-0000-000000000000', undefined, null]) {
      expect(await refusal(svc.remove(CALLER, { nIid }))).toEqual(['invalid', 'An issue id is required']);
    }
    const many = Array.from({ length: 501 }, (_, i) => `61111111-1111-4111-8111-${String(i).padStart(12, '0')}`);
    for (const jIids of [[], undefined, null, 'x', [ISSUE, 'nope'], [ISSUE, '00000000-0000-0000-0000-000000000000'], many] as any[]) {
      expect(await refusal(svc.removeMany(CALLER, { jIids }))).toEqual(['invalid', 'Issue ids are required']);
    }
    expect(lookups).toEqual([]);
    expect(calls).toEqual([]);
  });

  it('a failed look-up is unavailable with fixed text (no database text) and deletes nothing', async () => {
    const { svc, calls } = build(true);
    for (const run of [() => svc.remove(CALLER, { nIid: ISSUE }), () => svc.removeMany(CALLER, { jIids: [ISSUE] })]) {
      let caught: unknown;
      try { await run(); } catch (error) { caught = error; }
      expect(caught).toBeInstanceOf(DomainError);
      expect([(caught as DomainError).code, (caught as DomainError).message]).toEqual(['unavailable', 'Could not check access to this case']);
      expect(JSON.stringify({ ...(caught as DomainError), message: (caught as DomainError).message })).not.toMatch(/ECONNREFUSED|secret_table|select/i);
    }
    expect(calls).toEqual([]);
  });

  it('delete/multi/issue: one issue of another case refuses the whole list before any write', async () => {
    const { svc, calls } = build();
    expect(await refusal(svc.removeMany(CALLER, { jIids: [ISSUE, ISSUE_B] }))).toEqual(['forbidden', 'You are not permitted to delete these issues']);
    expect(await refusal(svc.removeMany(CALLER, { jIids: [ISSUE, ISSUE_UNKNOWN] }))).toEqual(['forbidden', 'You are not permitted to delete these issues']);
    expect(calls).toEqual([]);
  });

  it('checks the Caller, whatever user id the body carries', async () => {
    const { svc, calls, lookups } = build();
    expect(await refusal(svc.remove(as(STRANGER), { nIid: ISSUE, nUserid: ME, nMasterid: ME } as any))).toEqual(['forbidden', 'You are not permitted to delete this issue']);
    await svc.remove(CALLER, { nIid: ISSUE, nUserid: STRANGER, nMasterid: STRANGER } as any);
    expect(lookups.map(([, user]) => user)).toEqual([STRANGER, ME]);
    expect(calls).toHaveLength(1);
    expect(calls[0].params).toEqual(expect.objectContaining({ nUserid: ME, nMasterid: ME }));
  });

  describe('updateClaimDetail', () => {
    const claim = (nICid: unknown, more: Record<string, unknown> = {}) => ({ nICid, cCategory: 'Quantum', ...more }) as any;

    it('refuses a member of another case, an inactive team row, an ended member and an unknown claim; nothing is written', async () => {
      const { svc, calls } = build();
      for (const [user, nICid] of [[STRANGER, CLAIM], [INACTIVE, CLAIM], [ENDED, CLAIM], [ME, CLAIM_B], [ME, ISSUE_UNKNOWN]]) {
        expect([user, nICid, await refusal(svc.updateClaim(as(user), claim(nICid)))])
          .toEqual([user, nICid, ['forbidden', 'You are not permitted to change this claim']]);
      }
      expect(calls).toEqual([]);
    });

    it('an active member (or a platform admin on any case) updates, with the same SP arguments as before', async () => {
      const { svc, calls, lookups } = build();
      await expect(svc.updateClaim(CALLER, claim(CLAIM, { nUserid: STRANGER }))).resolves.toEqual({ msg: 1, value: 'Done' });
      await svc.updateClaim(as(ADMIN, { isPlatformAdmin: true }), claim(CLAIM_B));
      expect(calls).toEqual([
        { name: ISSUES_SP.updateClaim, schema: 'realtime', params: { nICid: CLAIM, cCategory: 'Quantum', nUserid: ME, nMasterid: ME } },
        { name: ISSUES_SP.updateClaim, schema: 'realtime', params: { nICid: CLAIM_B, cCategory: 'Quantum', nUserid: ADMIN, nMasterid: ADMIN } },
      ]);
      expect(lookups).toEqual([['claim', ME, [CLAIM]], ['claim', ADMIN, [CLAIM_B]]]);
    });

    it('answers invalid for a malformed, nil or missing claim id; a failed look-up is unavailable; nothing is written', async () => {
      const { svc, calls, lookups } = build();
      for (const nICid of ['not-a-uuid', '00000000-0000-0000-0000-000000000000', undefined, null]) {
        expect(await refusal(svc.updateClaim(CALLER, claim(nICid)))).toEqual(['invalid', 'A claim id is required']);
      }
      expect(lookups).toEqual([]);
      const broken = build(true);
      expect(await refusal(broken.svc.updateClaim(CALLER, claim(CLAIM)))).toEqual(['unavailable', 'Could not check access to this case']);
      expect([...calls, ...broken.calls]).toEqual([]);
    });
  });

  it('an edge caller\'s case list is a ceiling on top of membership', async () => {
    const { svc, calls } = build();
    const edge = (cases: string[]) => as(STRANGER, { family: 'edge-online', caseScope: cases });
    expect(await refusal(svc.remove(edge([CASE]), { nIid: ISSUE_B }))).toEqual(['forbidden', 'You are not permitted to delete this issue']);
    await svc.remove(edge([CASE_B]), { nIid: ISSUE_B });
    expect(calls.map((c) => c.params.nIid)).toEqual([ISSUE_B]);
  });
});
