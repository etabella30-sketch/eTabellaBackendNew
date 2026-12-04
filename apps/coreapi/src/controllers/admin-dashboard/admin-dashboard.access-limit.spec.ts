import 'reflect-metadata';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';
import { AdminDashboardController } from './admin-dashboard.controller';
import { AdminDashboardService } from '../../services/admin-dashboard/admin-dashboard.service';
import { AdminUserListReq } from '../../interfaces/admin-dashboard.interface';

const ID = '3aecc24a-98b8-46ca-8209-1f7a2584d679';

describe('admin-dashboard/users (access limit)', () => {
  it('the controller passes the query to the service and returns its answer', async () => {
    const service = { getUsers: jest.fn().mockResolvedValue({ msg: 1, jRows: [] }) };
    const controller = new AdminDashboardController(service as any);
    const query = { cFilter: 'ended', nMasterid: ID };
    await expect(controller.getUsers(query as any)).resolves.toEqual({ msg: 1, jRows: [] });
    expect(service.getUsers).toHaveBeenCalledWith(query);
  });

  it('the service calls admin_userlist and returns the first row', async () => {
    const executeRef = jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1, jRows: [] }]] });
    const service = new AdminDashboardService({ executeRef } as any);
    const query = { cSearch: 'a', cFilter: 'all', pageNumber: 2, pageSize: 10, nMasterid: ID };
    await expect(service.getUsers(query as any)).resolves.toEqual({ msg: 1, jRows: [] });
    expect(executeRef).toHaveBeenCalledWith('admin_userlist', query);
  });

  it('the service answers msg -1 when the database call fails', async () => {
    const executeRef = jest.fn().mockResolvedValue({ success: false, error: 'boom' });
    const service = new AdminDashboardService({ executeRef } as any);
    await expect(service.getUsers({ nMasterid: ID } as any)).resolves.toMatchObject({ msg: -1 });
  });

  describe('AdminUserListReq validation (global pipe options)', () => {
    const check = (plain: object) =>
      validate(plainToInstance(AdminUserListReq, plain), { whitelist: true, forbidNonWhitelisted: true });

    it('accepts an empty query plus the injected nMasterid, and every field together', async () => {
      expect(await check({ nMasterid: ID })).toHaveLength(0);
      expect(await check({ cSearch: 'ann', cFilter: 'disabled', pageNumber: '2', pageSize: '50', nMasterid: ID })).toHaveLength(0);
    });

    it('turns the query-string numbers into numbers', () => {
      const dto = plainToInstance(AdminUserListReq, { pageNumber: '2', pageSize: '50', nMasterid: ID });
      expect(dto.pageNumber).toBe(2);
      expect(dto.pageSize).toBe(50);
    });

    it('rejects an unknown filter, a bad page size and unknown keys', async () => {
      expect(await check({ cFilter: 'everyone', nMasterid: ID })).not.toHaveLength(0);
      expect(await check({ pageSize: '101', nMasterid: ID })).not.toHaveLength(0);
      expect(await check({ pageNumber: 'abc', nMasterid: ID })).not.toHaveLength(0);
      expect(await check({ nMasterid: ID, extra: 1 })).not.toHaveLength(0);
    });
  });
});
