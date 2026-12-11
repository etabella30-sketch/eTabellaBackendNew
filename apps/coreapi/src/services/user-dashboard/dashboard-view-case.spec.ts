import { UserDashboardService } from './user-dashboard.service';

/**
 * Case card plan C1 (b) + owner 2026-12-11 ("grey it out"): a case where the caller's View case is off stays on their
 * dashboard list, greyed by the front end, but the server sends only what the grey card shows (id, name, number, last
 * update, the deny list). Its teams and people are not sent. A super admin sees everything, as before.
 */
describe('UserDashboardService.getCaseList: cases without View case (Case card plan C1 b)', () => {
  const OPEN = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  const SHUT = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  const T_OPEN = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
  const T_SHUT = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
  const USER = '11111111-1111-4111-8111-111111111111';

  const page = () => [
    [
      { nCaseid: OPEN, cCasename: 'Open v Case', cCaseno: 'O1', dUpdateDt: '2026-12-10', jPermission: null, nSesid: 's-open' },
      { nCaseid: SHUT, cCasename: 'Shut v Case', cCaseno: 'S1', dUpdateDt: '2026-12-09', jPermission: ['PT', 'VC'], nSesid: 's-shut' },
    ],
    [
      { nTeamid: T_OPEN, cTeamname: 'Open team', nCaseid: OPEN },
      { nTeamid: T_SHUT, cTeamname: 'Shut team', nCaseid: SHUT },
    ],
    [
      { teams: [T_OPEN, T_SHUT], nUserid: 'u-both', cFname: 'Both', cLname: 'Teams', cProfile: null, nRoleid: 'r1' },
      { teams: [T_SHUT], nUserid: 'u-shut', cFname: 'Only', cLname: 'Shut', cProfile: null, nRoleid: 'r1' },
      { teams: [T_OPEN], nUserid: 'u-open', cFname: 'Only', cLname: 'Open', cProfile: null, nRoleid: 'r1' },
    ],
    [{ nTotalCount: 2 }],
  ];

  const make = (data: unknown) => {
    const db = { executeRef: jest.fn(async () => data) };
    return { service: new UserDashboardService(db as any), db };
  };

  it('keeps the case row with only the grey card fields, and drops its teams and its people', async () => {
    const { service } = make({ success: true, data: page() });
    const [cases, teams, users, total] = await service.getCaseList({ pageNumber: 1, nMasterid: USER } as any, false);
    expect(cases).toEqual([
      expect.objectContaining({ nCaseid: OPEN, nSesid: 's-open' }),
      { nCaseid: SHUT, cCasename: 'Shut v Case', cCaseno: 'S1', dUpdateDt: '2026-12-09', jPermission: ['PT', 'VC'] },
    ]);
    expect(teams.map((t: any) => t.nTeamid)).toEqual([T_OPEN]);
    expect(users.map((u: any) => [u.nUserid, u.teams])).toEqual([['u-both', [T_OPEN]], ['u-open', [T_OPEN]]]);
    expect(total).toEqual([{ nTotalCount: 2 }]);
  });

  it('leaves the page untouched for a super admin', async () => {
    const { service } = make({ success: true, data: page() });
    expect(await service.getCaseList({ pageNumber: 1, nMasterid: USER } as any, true)).toEqual(page());
  });

  it('leaves the page untouched when no case has View case off', async () => {
    const data = page();
    data[0][1] = { ...data[0][1], jPermission: ['PT'] } as any;
    const { service } = make({ success: true, data });
    expect(await service.getCaseList({ pageNumber: 1, nMasterid: USER } as any, false)).toEqual(data);
  });

  it('still asks the procedure for four cursors and returns its failure as before', async () => {
    const { service, db } = make({ success: false, error: 'down' });
    expect(await service.getCaseList({ pageNumber: 1, nMasterid: USER } as any, false)).toEqual({ msg: -1, value: 'Failed to fetch', error: 'down' });
    expect(db.executeRef).toHaveBeenCalledWith('dashboard', expect.objectContaining({ ref: 4 }));
  });

  it('passes an unexpected shape through rather than failing', async () => {
    const { service } = make({ success: true, data: [null] });
    expect(await service.getCaseList({ pageNumber: 1, nMasterid: USER } as any, false)).toEqual([null]);
  });
});
