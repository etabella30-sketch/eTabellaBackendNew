import { CASE_ACCESS_ENFORCE_ENV } from '@app/global/case-access/case-access.interceptor';
import { UserDashboardService } from './user-dashboard.service';
import { CASE_ZONE_SQL, serverDefaultZone } from '../team/team-setup/access-limit-zone';

/*
 * Task 27 fix round 1, I1: every user-dashboard/endedcases row carries cTimezone, the zone the person's last valid day
 * is shown in (the case zone, else the server default, else UTC), so the dashboard card never shows the next day.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const C1 = '44444444-4444-4444-8444-444444444444';
const C2 = '55555555-5555-4555-8555-555555555555';

describe('user-dashboard/endedcases carries the case time zone (Task 27 fix 1, I1)', () => {
  // Task 30 R2: the ended cases are reported only with the release switch on (off: none, see ended-cases-switch.spec.ts).
  const saved = process.env[CASE_ACCESS_ENFORCE_ENV];
  beforeEach(() => { process.env[CASE_ACCESS_ENFORCE_ENV] = 'true'; });
  afterEach(() => {
    if (saved === undefined) delete process.env[CASE_ACCESS_ENFORCE_ENV];
    else process.env[CASE_ACCESS_ENFORCE_ENV] = saved;
  });
  const page = () => ({
    msg: 1,
    jRows: [
      { nCaseid: C1, cCasename: 'A', dAccessEnd: '2027-01-15T00:00:00+00:00' },
      { nCaseid: C2, cCasename: 'B', dAccessEnd: '2027-01-14T18:30:00+00:00' },
    ],
  });

  it('adds cTimezone to every row with one zone query', async () => {
    const executeRef = jest.fn(async () => ({ success: true, data: [[page()]] }));
    const rowQuery = jest.fn(async () => ({ success: true, data: [{ nCaseid: C1, cZone: 'Europe/London' }, { nCaseid: C2, cZone: null }] }));
    const out = await new UserDashboardService({ executeRef, rowQuery } as any).getEndedCases({ nMasterid: ME } as any);

    expect(rowQuery).toHaveBeenCalledTimes(1);
    expect(rowQuery).toHaveBeenCalledWith(CASE_ZONE_SQL, [[C1, C2]]);
    expect(out.jRows).toEqual([
      { nCaseid: C1, cCasename: 'A', dAccessEnd: '2027-01-15T00:00:00+00:00', cTimezone: 'Europe/London' },
      { nCaseid: C2, cCasename: 'B', dAccessEnd: '2027-01-14T18:30:00+00:00', cTimezone: serverDefaultZone() },
    ]);
  });

  it('no rows: no zone query', async () => {
    const executeRef = jest.fn(async () => ({ success: true, data: [[{ msg: 1, jRows: [] }]] }));
    const rowQuery = jest.fn();
    const out = await new UserDashboardService({ executeRef, rowQuery } as any).getEndedCases({ nMasterid: ME } as any);
    expect(out).toEqual({ msg: 1, jRows: [] });
    expect(rowQuery).not.toHaveBeenCalled();
  });

  it('a failed zone read leaves the answer unchanged (the card falls back)', async () => {
    const executeRef = jest.fn(async () => ({ success: true, data: [[page()]] }));
    const rowQuery = jest.fn(async () => ({ success: false, error: 'x' }));
    const out = await new UserDashboardService({ executeRef, rowQuery } as any).getEndedCases({ nMasterid: ME } as any);
    expect(out).toEqual(page());
  });
});
