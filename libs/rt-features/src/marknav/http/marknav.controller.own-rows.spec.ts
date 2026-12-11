import { CASE_ACCESS_ASSIGNED_ONLY_KEY } from '@app/permissions';
import { MarkNavigatorController } from './marknav.controller';

/*
 * Task 31 fix round 2 (re-review out of scope 4): GET marknav/all for a caller marked assigned-only by the cloud
 * interceptor answers their own marks, doc links and facts only (realtime.et_navigate_get_all reads owner OR shared).
 * Without the mark (members; the venue box, which sets none) the answer is unchanged.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const F_MINE = 'f1111111-1111-4111-8111-111111111111';
const F_SHARED = 'f2222222-2222-4222-8222-222222222222';
const ANSWER = [
  [{ nFSid: F_MINE, nUserid: ME }, { nFSid: F_SHARED, nUserid: OTHER }, { nDocid: 'd', nUserid: OTHER }],
  [{ jFSids: [F_MINE, F_SHARED] }],
  [{ nFSid: F_SHARED, nFMLid: 'l' }],
];
const caller = { userId: ME, family: 'cloud-jwt', isPlatformAdmin: false } as any;

describe('marknav/all: own rows only for an assigned-only caller (Task 31 fix round 2, out of scope 4)', () => {
  const ops = { all: jest.fn(async () => JSON.parse(JSON.stringify(ANSWER))), quickMarks: jest.fn() };
  const ctrl = new MarkNavigatorController(ops as any);

  it('assigned-only: my fact only, its issue entry, no shared links', async () => {
    expect(await ctrl.all(caller, {} as any, { [CASE_ACCESS_ASSIGNED_ONLY_KEY]: true })).toEqual([
      [ANSWER[0][0]], [{ jFSids: [F_MINE] }], [],
    ]);
  });

  it('no mark (a member, or the box): unchanged', async () => {
    expect(await ctrl.all(caller, {} as any, {})).toEqual(ANSWER);
    expect(await ctrl.all(caller, {} as any)).toEqual(ANSWER);
  });
});
