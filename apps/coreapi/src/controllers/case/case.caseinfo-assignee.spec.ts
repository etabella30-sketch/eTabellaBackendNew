import 'reflect-metadata';
import { CASE_ACCESS_ASSIGNED_ONLY } from '@app/global/case-access';
import { caseAccessSessionRouteOf } from '@app/permissions';
import { CaseController } from './case.controller';

/**
 * Task 31 fix round 1 (review I4): the 3.0 RT page loads case/caseinfo for its header (cCasename, cCaseno;
 * realtime-page.component.ts caseTitle / caseNumber). A person with no active team row who is assigned to a session of
 * the case gets those header fields only; everyone else with no active row stays no_access (the gate); a member gets
 * the whole row as before.
 */
const C1 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ROW = { msg: 1, nCaseid: C1, cCasename: 'DOCKER-TEST', cCaseno: '17/17/17', cClaimant: 'x', cRespondent: 'y', jHearing: [1], cDesc: 'z' };

function build() {
  // viewCaseOn: View case on (Case card plan C1 b, 2026-12-11); the member tests below are about the row's shape.
  const service = { getCaseDetail: jest.fn(async () => ({ ...ROW })), viewCaseOn: jest.fn(async () => true) };
  return { ctrl: new CaseController(service as any), service };
}

describe('case/caseinfo for a session assignee (Task 31 fix round 1, I4)', () => {
  it('carries the case scope (an assignment to a session of the case lets the person in; no assignment: no_access)', () => {
    expect(caseAccessSessionRouteOf(CaseController.prototype.getCaseinfo)?.scope).toBe('case');
  });

  it('an assignee (request marked by the gate) gets only the RT header fields', async () => {
    const { ctrl } = build();
    const res = await ctrl.getCaseinfo({ nCaseid: C1 } as any, { [CASE_ACCESS_ASSIGNED_ONLY]: true } as any);
    expect(res).toEqual({ msg: 1, nCaseid: C1, cCasename: 'DOCKER-TEST', cCaseno: '17/17/17' });
  });

  it('a member gets the whole row as before', async () => {
    const { ctrl } = build();
    expect(await ctrl.getCaseinfo({ nCaseid: C1 } as any, {} as any)).toEqual(ROW);
  });

  it('an assignee is not asked for View case (the header fields only, as before)', async () => {
    const { ctrl, service } = build();
    await ctrl.getCaseinfo({ nCaseid: C1 } as any, { [CASE_ACCESS_ASSIGNED_ONLY]: true } as any);
    expect(service.viewCaseOn).not.toHaveBeenCalled();
  });

  it('a failure row passes through unchanged', async () => {
    const { ctrl, service } = build();
    service.getCaseDetail.mockResolvedValueOnce({ msg: -1, value: 'Failed to fetch' } as any);
    expect(await ctrl.getCaseinfo({ nCaseid: C1 } as any, { [CASE_ACCESS_ASSIGNED_ONLY]: true } as any)).toEqual({ msg: -1, value: 'Failed to fetch' });
  });
});
