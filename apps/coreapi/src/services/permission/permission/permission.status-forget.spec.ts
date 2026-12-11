import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { PermissionService } from './permission.service';

/*
 * Task 30 R1: an inactive team row is no case access. The process that changes a status forgets its own cached gate
 * answers for that case at once (other processes see it within the gate's 60 s pass TTL, as for a new limit).
 */
const CASE = '33333333-3333-4333-8333-333333333333';
const USER = '22222222-2222-4222-8222-222222222222';
const ADMIN = '11111111-1111-4111-8111-111111111111';
const ROLE = '44444444-4444-4444-8444-444444444444';
const superReq = { isAdmin: true } as never;

function make(success = true) {
  const db = { executeRef: jest.fn(async () => (success ? { success: true, data: [[{ msg: 1 }]] } : { success: false, error: 'x' })) };
  const gate = { forget: jest.fn(), forgetCase: jest.fn() };
  const service = new PermissionService(db as unknown as DbService, {} as RedisDbService, undefined, gate as never);
  return { db, gate, service };
}

describe('PermissionService status changes forget the cached case-access answers (Task 30 R1)', () => {
  it.each(['I', 'A'])('usermanage %s: forgets that person in that case after the write', async (cStatus) => {
    const m = make();
    await m.service.updateUserStatus({ nCaseid: CASE, nUserid: USER, nMasterid: ADMIN, cStatus } as never, superReq);
    expect(m.gate.forget).toHaveBeenCalledWith(USER, CASE);
  });

  it('rolestatus: forgets every cached answer of that case (all holders of the role changed)', async () => {
    const m = make();
    await m.service.updateStatus({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN, cStatus: 'I' } as never, superReq);
    expect(m.gate.forgetCase).toHaveBeenCalledWith(CASE);
  });

  it('a failed write forgets nothing', async () => {
    const m = make(false);
    await m.service.updateUserStatus({ nCaseid: CASE, nUserid: USER, nMasterid: ADMIN, cStatus: 'I' } as never, superReq);
    await m.service.updateStatus({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN, cStatus: 'I' } as never, superReq);
    expect(m.gate.forget).not.toHaveBeenCalled();
    expect(m.gate.forgetCase).not.toHaveBeenCalled();
  });

  it('without a gate (a module that has none) the write still succeeds', async () => {
    const db = { executeRef: jest.fn(async () => ({ success: true, data: [[{ msg: 1 }]] })) };
    const service = new PermissionService(db as unknown as DbService, {} as RedisDbService);
    await expect(service.updateUserStatus({ nCaseid: CASE, nUserid: USER, nMasterid: ADMIN, cStatus: 'I' } as never, superReq)).resolves.toEqual({ msg: 1 });
  });
});
