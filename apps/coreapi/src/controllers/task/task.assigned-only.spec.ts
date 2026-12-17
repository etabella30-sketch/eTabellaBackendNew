import { CASE_ACCESS_ASSIGNED_ONLY } from '@app/global/case-access';
import { TaskController } from './task.controller';

/**
 * Task 31 fix round 1 (review I2, rulings Q1 / Q3): et_task_list returns the caller's own tasks AND tasks shared with
 * them (TaskShared). A caller who reached the case only through a session assignment (no active team row; the
 * interceptor marks the request) gets their own tasks only, and the share rows of those tasks only. Members unchanged.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const T_OWN = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const T_SHARED = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const SP = [
  [{ nTaskid: T_OWN, nCreateId: ME, cSubject: 'mine' }, { nTaskid: T_SHARED, nCreateId: OTHER, cSubject: 'shared with me' }],
  [{ nTaskid: T_OWN, nUserid: OTHER }, { nTaskid: T_SHARED, nUserid: ME }],
];

function build() {
  const service = { getTasklist: jest.fn(async () => JSON.parse(JSON.stringify(SP))) };
  return { ctrl: new TaskController(service as any), service };
}

describe('task/gettask for an assignee with no team row (Task 31 fix round 1, I2)', () => {
  it('drops the tasks shared with them and those tasks\' share rows', async () => {
    const { ctrl } = build();
    const res = await ctrl.getTasklist({ nCaseid: 'c', nMasterid: ME } as any, { [CASE_ACCESS_ASSIGNED_ONLY]: true } as any);
    expect(res).toEqual([[SP[0][0]], [SP[1][0]]]);
  });

  it('a member (request not marked) gets the SP answer unchanged', async () => {
    const { ctrl } = build();
    expect(await ctrl.getTasklist({ nCaseid: 'c', nMasterid: ME } as any, {} as any)).toEqual(SP);
  });

  it('a failure row passes through untouched', async () => {
    const { ctrl, service } = build();
    service.getTasklist.mockResolvedValueOnce([{ msg: -1, value: 'Failed to fetch' }]);
    expect(await ctrl.getTasklist({ nMasterid: ME } as any, { [CASE_ACCESS_ASSIGNED_ONLY]: true } as any)).toEqual([{ msg: -1, value: 'Failed to fetch' }]);
  });
});
