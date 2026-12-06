import 'reflect-metadata';
import { RequestMethod } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';
import { TeamSetupController } from './team-setup.controller';
import { TeamSetupService } from '../../services/team/team-setup/team-setup.service';
import { TeamSetupModule } from '../../modules/team/team-setup.module';
import { CaseAdminMiddleware } from '@app/global/middleware/case.admin.middleware';
import { AccessLimitListReq, AccessLimitSetReq } from '../../interfaces/team-setup.interface';

const CASE = '44444444-4444-4444-8444-444444444444';
const USER = '22222222-2222-4222-8222-222222222222';
const ME = '11111111-1111-4111-8111-111111111111';

describe('team-setup access limits', () => {
  describe('controller', () => {
    it('GET accesslimits passes the query to the service', async () => {
      const service = { getAccessLimits: jest.fn().mockResolvedValue({ msg: 1, jRows: [] }) };
      const controller = new TeamSetupController(service as any);
      const query = { nCaseid: CASE, nMasterid: ME };
      await expect(controller.getAccessLimits(query as any)).resolves.toEqual({ msg: 1, jRows: [] });
      expect(service.getAccessLimits).toHaveBeenCalledWith(query);
    });

    it('POST accesslimit passes the body to the service', async () => {
      const service = { setAccessLimit: jest.fn().mockResolvedValue({ msg: 1 }) };
      const controller = new TeamSetupController(service as any);
      const body = { nCaseid: CASE, nUserid: USER, dAccessEnd: null, nMasterid: ME };
      await expect(controller.setAccessLimit(body as any)).resolves.toEqual({ msg: 1 });
      expect(service.setAccessLimit).toHaveBeenCalledWith(body);
    });
  });

  describe('service', () => {
    const make = (executeRef: jest.Mock) => {
      const gate = { forget: jest.fn() };
      const service = new TeamSetupService({ executeRef } as any, {} as any, {} as any, gate as any);
      return { service, gate };
    };

    it('getAccessLimits calls accesslimit_list and returns the first row', async () => {
      const executeRef = jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1, jRows: [] }]] });
      const { service } = make(executeRef);
      const query = { nCaseid: CASE, nMasterid: ME };
      await expect(service.getAccessLimits(query as any)).resolves.toEqual({ msg: 1, jRows: [] });
      expect(executeRef).toHaveBeenCalledWith('case_accesslimit_list', query);
    });

    it('getAccessLimits answers msg -1 on a database failure', async () => {
      const { service } = make(jest.fn().mockResolvedValue({ success: false, error: 'x' }));
      const out = await service.getAccessLimits({} as any);
      expect(out).toEqual({ msg: -1, value: 'Could not read the access limits' });
    });

    it('getAccessLimits answers msg -1 on an empty or missing cursor', async () => {
      for (const data of [[], [[]], undefined]) {
        const { service } = make(jest.fn().mockResolvedValue({ success: true, data }));
        await expect(service.getAccessLimits({} as any)).resolves.toMatchObject({ msg: -1 });
      }
    });

    it('setAccessLimit calls accesslimit_set and forgets the cached verdict only when msg is 1', async () => {
      const body = { nCaseid: CASE, nUserid: USER, dAccessEnd: '2027-01-14T23:59:59.000Z', nMasterid: ME };
      const ok = make(jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Updated' }]] }));
      await expect(ok.service.setAccessLimit(body as any)).resolves.toEqual({ msg: 1, value: 'Updated' });
      expect(ok.gate.forget).toHaveBeenCalledWith(USER, CASE);

      const executeRef = jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1 }]] });
      const refused = make(executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] }));
      await refused.service.setAccessLimit(body as any);
      expect(executeRef).toHaveBeenCalledWith('case_accesslimit_set', body);
      expect(refused.gate.forget).not.toHaveBeenCalled();
    });

    it('setAccessLimit does not forget when the database call fails', async () => {
      const failed = make(jest.fn().mockResolvedValue({ success: false, error: 'x' }));
      const out = await failed.service.setAccessLimit({ nCaseid: CASE, nUserid: USER } as any);
      expect(out).toEqual({ msg: -1, value: 'Could not save the access limit' });
      expect(JSON.stringify(out)).not.toContain('"x"');
      expect(failed.gate.forget).not.toHaveBeenCalled();
    });

    it('setAccessLimit answers msg -1 and does not forget on an empty or missing cursor', async () => {
      for (const data of [[], [[]], undefined]) {
        const empty = make(jest.fn().mockResolvedValue({ success: true, data }));
        await expect(empty.service.setAccessLimit({ nCaseid: CASE, nUserid: USER } as any)).resolves.toMatchObject({ msg: -1 });
        expect(empty.gate.forget).not.toHaveBeenCalled();
      }
    });

    it('setAccessLimit forgets when msg arrives as the string "1"', async () => {
      const ok = make(jest.fn().mockResolvedValue({ success: true, data: [[{ msg: '1' }]] }));
      await ok.service.setAccessLimit({ nCaseid: CASE, nUserid: USER } as any);
      expect(ok.gate.forget).toHaveBeenCalledWith(USER, CASE);
    });

    it('the POST route has no LogInterceptor', () => {
      expect(Reflect.getMetadata('__interceptors__', TeamSetupController.prototype.setAccessLimit)).toBeUndefined();
    });
  });

  describe('TeamSetupModule', () => {
    it('puts both new routes behind CaseAdminMiddleware', () => {
      const chains: any[] = [];
      const consumer: any = { apply: (...middleware: any[]) => ({ forRoutes: (...routes: any[]) => { chains.push({ middleware, routes }); return consumer; } }) };
      new TeamSetupModule().configure(consumer);
      const caseAdmin = chains.find((c) => c.middleware[0] === CaseAdminMiddleware);
      expect(caseAdmin.routes).toEqual(expect.arrayContaining([
        { path: 'team-setup/accesslimits', method: RequestMethod.ALL },
        { path: 'team-setup/accesslimit', method: RequestMethod.ALL },
      ]));
    });
  });

  describe('DTO validation (global pipe options)', () => {
    const set = (plain: object) =>
      validate(plainToInstance(AccessLimitSetReq, plain), { whitelist: true, forbidNonWhitelisted: true });
    const base = { nCaseid: CASE, nUserid: USER, nMasterid: ME };

    // Task 27 R4: a bare day (the last valid day in the case time zone) is now accepted; it was rejected before.
    it.each([null, '2027-01-14', '2027-01-14T23:59:59.000Z', '2027-01-14T23:59:59Z', '2027-01-14T23:59:59+05:30', '2027-01-14T23:59:59.5-08:00'])(
      'accepts dAccessEnd %p', async (v) => {
        expect(await set({ ...base, dAccessEnd: v })).toHaveLength(0);
      });

    it.each([
      ['an impossible day', '2027-02-30'],
      ['a date-time without an offset', '2027-01-14T23:59:59'],
      ['now', 'now'],
      ['today', 'today'],
      ['tomorrow', 'tomorrow'],
      ['an empty string', ''],
      ['a number', 1799999999],
      ['an impossible date', '2027-13-45T23:59:59Z'],
      ['an offset without a colon', '2027-01-14T23:59:59+0530'],
    ])('rejects dAccessEnd as %s', async (_label, v) => {
      expect(await set({ ...base, dAccessEnd: v })).not.toHaveLength(0);
    });

    it.each([
      ['an array', ['2027-01-14T23:59:59Z']],
      ['an object', { a: 1 }],
      ['a lower-case z', '2027-01-14T23:59:59z'],
      ['a leading space', ' 2027-01-14T23:59:59Z'],
      ['a trailing space', '2027-01-14T23:59:59Z '],
      ['a trailing newline', '2027-01-14T23:59:59Z\n'],
      ['boolean true', true],
    ])('rejects dAccessEnd as %s', async (_l, v) => {
      expect(await set({ ...base, dAccessEnd: v })).not.toHaveLength(0);
    });

    it.each(['abc', '', '123', '44444444-4444-4444-8444-44444444444'])('rejects nCaseid / nUserid %p', async (v) => {
      expect(await set({ ...base, nCaseid: v, dAccessEnd: null })).not.toHaveLength(0);
      expect(await set({ ...base, nUserid: v, dAccessEnd: null })).not.toHaveLength(0);
    });

    it('rejects a missing dAccessEnd key', async () => {
      expect(await set(base)).not.toHaveLength(0);
    });

    it('rejects a missing nCaseid, a missing nUserid and unknown keys', async () => {
      expect(await set({ nUserid: USER, dAccessEnd: null, nMasterid: ME })).not.toHaveLength(0);
      expect(await set({ nCaseid: CASE, dAccessEnd: null, nMasterid: ME })).not.toHaveLength(0);
      expect(await set({ ...base, dAccessEnd: null, extra: 1 })).not.toHaveLength(0);
    });

    it('the list query needs nCaseid', async () => {
      const list = (plain: object) =>
        validate(plainToInstance(AccessLimitListReq, plain), { whitelist: true, forbidNonWhitelisted: true });
      expect(await list({ nCaseid: CASE, nMasterid: ME })).toHaveLength(0);
      expect(await list({ nMasterid: ME })).not.toHaveLength(0);
    });
  });
});
