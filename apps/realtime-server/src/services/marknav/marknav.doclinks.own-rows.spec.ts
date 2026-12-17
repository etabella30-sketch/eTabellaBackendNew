import { CASE_ACCESS_ASSIGNED_ONLY_KEY } from '@app/permissions';
import { MarknavController } from '../../controllers/marknav/marknav.controller';
import { MarknavService } from './marknav.service';

/*
 * Task 31 fix round 3 (review M4): marknav/doclinks (et_marknav_doclinks) lists the caller's DocLinks OR DocLinks shared
 * with them (DMShared). A caller with no active team row (the interceptor's assigned-only mark) gets their own rows only,
 * as the other Mark Navigator lists do since round 2 (OOS4). Today the SP fails for such a caller (NULL nTeamid in its
 * dynamic SQL, owner decision 3), so this keeps the answer own-only once that SP is fixed. Members are unchanged.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const SES = '33333333-3333-4333-8333-333333333333';
const ROWS = [
  { nDocid: 'd1', nUserid: ME, cCreateby: 'Me' },
  { nDocid: 'd2', nUserid: OTHER, cCreateby: 'Other', t_shared: true },
  { nDocid: 'd3', nUserid: ME.toUpperCase(), cCreateby: 'Me' },
];

function build(answer: any = { success: true, data: [ROWS] }) {
  const db = { executeRef: jest.fn(async () => JSON.parse(JSON.stringify(answer))), rowQuery: jest.fn() };
  return { svc: new MarknavService(db as any), db };
}

describe('marknav/doclinks: own rows only for an assigned-only caller (Task 31 fix round 3, M4)', () => {
  it('members (no option, or ownOnly false): the SP answer unchanged', async () => {
    expect(await build().svc.getDoclinks({ nSesid: SES } as any)).toEqual([ROWS]);
    expect(await build().svc.getDoclinks({ nSesid: SES } as any, { ownOnly: false, callerId: ME })).toEqual([ROWS]);
  });

  it('assigned-only: only the DocLinks the caller made (shared ones dropped)', async () => {
    expect(await build().svc.getDoclinks({ nSesid: SES } as any, { ownOnly: true, callerId: ME })).toEqual([[ROWS[0], ROWS[2]]]);
  });

  it('assigned-only without a caller id: nothing (fail closed); a failure answer passes through', async () => {
    expect(await build().svc.getDoclinks({ nSesid: SES } as any, { ownOnly: true, callerId: undefined })).toEqual([[]]);
    expect(await build({ success: false, error: 'x' }).svc.getDoclinks({ nSesid: SES } as any, { ownOnly: true, callerId: ME }))
      .toEqual([{ msg: -1, value: 'Failed ', error: 'x' }]);
  });

  it('the controller passes the interceptor mark and the caller', async () => {
    const svc = { getDoclinks: jest.fn(async () => []) };
    const ctrl = new MarknavController(svc as any);
    await ctrl.getDocLinks({ nSesid: SES } as any, { user: { userId: ME }, [CASE_ACCESS_ASSIGNED_ONLY_KEY]: true } as any);
    await ctrl.getDocLinks({ nSesid: SES } as any, { user: { userId: ME } } as any);
    expect(svc.getDoclinks.mock.calls).toEqual([
      [{ nSesid: SES }, { ownOnly: true, callerId: ME }],
      [{ nSesid: SES }, { ownOnly: false, callerId: ME }],
    ]);
  });
});
