import { CASE_ACCESS_ENFORCE_ENV } from '@app/global/case-access/case-access.interceptor';
import { UserDashboardService } from './user-dashboard.service';

/*
 * Task 30 R2 (FAIL 2): with the release switch OFF the access limit is not enforced, so user-dashboard/endedcases must not
 * report limit-ended cases (the dashboard would show "your access has ended" for a case the person can still open). The
 * switch is read on every call (isCaseAccessEnforced), so flipping it needs no restart of this service object.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const C1 = '44444444-4444-4444-8444-444444444444';

describe('user-dashboard/endedcases follows the release switch (Task 30 R2)', () => {
  const saved = process.env[CASE_ACCESS_ENFORCE_ENV];
  afterEach(() => {
    if (saved === undefined) delete process.env[CASE_ACCESS_ENFORCE_ENV];
    else process.env[CASE_ACCESS_ENFORCE_ENV] = saved;
  });

  const make = () => {
    const executeRef = jest.fn(async () => ({ success: true, data: [[{ msg: 1, jRows: [{ nCaseid: C1, cCasename: 'A', dAccessEnd: '2020-01-01T00:00:00+00:00' }] }]] }));
    const rowQuery = jest.fn(async () => ({ success: true, data: [{ nCaseid: C1, cZone: 'UTC' }] }));
    return { executeRef, rowQuery, svc: new UserDashboardService({ executeRef, rowQuery } as any) };
  };

  it.each([[undefined], [''], ['false'], ['TRUE'], ['1']])('switch %p (off): no ended cases, the database is not asked', async (value) => {
    if (value === undefined) delete process.env[CASE_ACCESS_ENFORCE_ENV];
    else process.env[CASE_ACCESS_ENFORCE_ENV] = value;
    const { svc, executeRef, rowQuery } = make();
    await expect(svc.getEndedCases({ nMasterid: ME } as any)).resolves.toEqual({ msg: 1, jRows: [] });
    expect(executeRef).not.toHaveBeenCalled();
    expect(rowQuery).not.toHaveBeenCalled();
  });

  it('switch on: the ended cases are reported (unchanged)', async () => {
    process.env[CASE_ACCESS_ENFORCE_ENV] = 'true';
    const { svc, executeRef } = make();
    const out = await svc.getEndedCases({ nMasterid: ME } as any);
    expect(executeRef).toHaveBeenCalledWith('user_endedcases', { nMasterid: ME });
    expect(out.jRows.map((r: any) => r.nCaseid)).toEqual([C1]);
  });

  it('the switch is read on each call (on, then off, then on, same service object)', async () => {
    const { svc } = make();
    process.env[CASE_ACCESS_ENFORCE_ENV] = 'true';
    expect((await svc.getEndedCases({ nMasterid: ME } as any)).jRows).toHaveLength(1);
    process.env[CASE_ACCESS_ENFORCE_ENV] = 'false';
    expect((await svc.getEndedCases({ nMasterid: ME } as any)).jRows).toHaveLength(0);
    process.env[CASE_ACCESS_ENFORCE_ENV] = 'true';
    expect((await svc.getEndedCases({ nMasterid: ME } as any)).jRows).toHaveLength(1);
  });
});
