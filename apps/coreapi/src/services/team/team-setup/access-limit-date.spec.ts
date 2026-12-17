import 'reflect-metadata';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';
import { AccessLimitSetReq } from '../../../interfaces/team-setup.interface';
import { TeamSetupService } from './team-setup.service';
import { AdminDashboardService } from '../../admin-dashboard/admin-dashboard.service';
import { ACCESS_LIMIT_OLD_SQL } from './access-limit-audit';
import { CASE_ZONE_SQL, serverDefaultZone, startOfNextDayUtc } from './access-limit-zone';

/*
 * Task 27 R4: the FE sends the last valid day (YYYY-MM-DD); the server reads the case zone and stores the start of the
 * next day in that zone (UTC). The old full date-time input still works unchanged.
 */
const CASE = '44444444-4444-4444-8444-444444444444';
const CASE2 = '55555555-5555-4555-8555-555555555555';
const USER = '22222222-2222-4222-8222-222222222222';
const ME = '11111111-1111-4111-8111-111111111111';

describe('access limit as a day in the case time zone (Task 27 R4)', () => {
  const quiet = { error: jest.fn(), warn: jest.fn(), log: jest.fn() };

  function make(opts: { zone?: string | null; zoneFails?: boolean; sp?: any } = {}) {
    const executeRef = jest.fn(async (_name: string, p: any) => opts.sp ?? { success: true, data: [[{ msg: 1, value: 'Updated', dAccessEnd: p.dAccessEnd ? new Date(p.dAccessEnd) : null }]] });
    const rowQuery = jest.fn(async (sql: string, params: any[]) => {
      if (sql === ACCESS_LIMIT_OLD_SQL) return { success: true, data: [{ dOld: null, nRows: 1 }] };
      if (sql === CASE_ZONE_SQL) {
        if (opts.zoneFails) return { success: false, error: 'x' };
        return { success: true, data: (params[0] as string[]).map((id) => ({ nCaseid: id, cZone: opts.zone === undefined ? null : opts.zone })) };
      }
      return { success: false };
    });
    const gate = { forget: jest.fn() };
    const eventLog = { insertLog: jest.fn(async () => [[{ nLogid: 'x' }]]) };
    const service = new TeamSetupService({ executeRef, rowQuery } as any, {} as any, {} as any, gate as any, undefined, eventLog as any);
    (service as any).logger = quiet;
    return { service, executeRef, rowQuery, gate, eventLog };
  }
  const sent = (executeRef: jest.Mock) => executeRef.mock.calls[0][1];

  beforeEach(() => jest.clearAllMocks());

  describe('setAccessLimit with a day', () => {
    it.each([
      ['Europe/London', '2027-01-14', '2027-01-15T00:00:00.000Z'],
      ['Europe/London', '2027-07-14', '2027-07-14T23:00:00.000Z'],
      ['Asia/Kolkata', '2027-01-14', '2027-01-14T18:30:00.000Z'],
      ['America/New_York', '2027-01-14', '2027-01-15T05:00:00.000Z'],
      ['America/New_York', '2027-03-13', '2027-03-14T05:00:00.000Z'],
      ['America/Santiago', '2026-09-05', '2026-09-06T04:00:00.000Z'],
    ])('case zone %s, day %s: stores %s and answers the day and the zone', async (zone, day, want) => {
      const { service, executeRef, rowQuery, gate } = make({ zone });
      const out = await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: day } as any);

      expect(rowQuery).toHaveBeenCalledWith(CASE_ZONE_SQL, [[CASE]]);
      expect(sent(executeRef)).toEqual({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: want });
      expect(out).toMatchObject({ msg: 1, value: 'Updated', dAccessDate: day, cTimezone: zone });
      expect(new Date(out.dAccessEnd).toISOString()).toBe(want);
      expect(gate.forget).toHaveBeenCalledWith(USER, CASE);
    });

    it('no case zone: the server default zone for sessions', async () => {
      const { service, executeRef } = make({ zone: null });
      const out = await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-01-14' } as any);
      const zone = serverDefaultZone();
      expect(sent(executeRef).dAccessEnd).toBe(startOfNextDayUtc('2027-01-14', zone)!.toISOString());
      expect(out.cTimezone).toBe(zone);
    });

    it('a case zone that is not an IANA name: the server default zone', async () => {
      const { service, executeRef } = make({ zone: 'Mars/Olympus' });
      await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-01-14' } as any);
      expect(sent(executeRef).dAccessEnd).toBe(startOfNextDayUtc('2027-01-14', serverDefaultZone())!.toISOString());
    });

    it('the case zone cannot be read: refused, nothing written, audited as failed zone_error', async () => {
      const { service, executeRef, gate, eventLog } = make({ zoneFails: true });
      const out = await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-01-14' } as any);
      expect(out).toEqual({ msg: -1, value: 'Could not read the case time zone' });
      expect(executeRef).not.toHaveBeenCalled();
      expect(gate.forget).not.toHaveBeenCalled();
      expect(eventLog.insertLog).toHaveBeenCalledTimes(1);
      expect((eventLog.insertLog.mock.calls[0] as any)[0].jData).toMatchObject({ cResult: 'failed', cCode: 'zone_error', dRequested: '2027-01-14' });
    });

    it('the audit entry carries the requested day, the zone and the stored boundary', async () => {
      const { service, eventLog } = make({ zone: 'Asia/Kolkata' });
      await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-01-14' } as any);
      expect((eventLog.insertLog.mock.calls[0] as any)[0].jData).toMatchObject({
        dRequested: '2027-01-14', dNew: '2027-01-14T18:30:00.000Z', cTimezone: 'Asia/Kolkata', cResult: 'updated', cCode: 'set',
      });
    });

    it('a refusal by the SP keeps the answer unchanged (no day, no zone added)', async () => {
      const { service } = make({ zone: 'Europe/London', sp: { success: true, data: [[{ msg: -1, value: 'Not allowed' }]] } });
      const out = await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-01-14' } as any);
      expect(out).toEqual({ msg: -1, value: 'Not allowed' });
    });
  });

  describe('backward compatibility', () => {
    it('a full date-time is passed through as before: no zone read, no day in the answer', async () => {
      const { service, executeRef, rowQuery } = make({ zone: 'Asia/Kolkata' });
      const body = { nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-01-14T23:59:59.000Z' };
      const out = await service.setAccessLimit({ ...body } as any);
      expect(rowQuery).not.toHaveBeenCalledWith(CASE_ZONE_SQL, expect.anything());
      expect(sent(executeRef)).toEqual(body);
      expect(out.dAccessDate).toBeUndefined();
    });

    it('a clear (null) reads no zone', async () => {
      const { service, executeRef, rowQuery } = make({ zone: 'Asia/Kolkata' });
      await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: null } as any);
      expect(rowQuery).not.toHaveBeenCalledWith(CASE_ZONE_SQL, expect.anything());
      expect(sent(executeRef).dAccessEnd).toBeNull();
    });
  });

  describe('the list answers the zone', () => {
    it('getAccessLimits adds cTimezone (case zone, else the server default)', async () => {
      const list = { success: true, data: [[{ msg: 1, jRows: [] }]] };
      const a = make({ zone: 'America/New_York', sp: list });
      await expect(a.service.getAccessLimits({ nCaseid: CASE, nMasterid: ME } as any)).resolves.toEqual({ msg: 1, jRows: [], cTimezone: 'America/New_York' });
      const b = make({ zone: null, sp: list });
      await expect(b.service.getAccessLimits({ nCaseid: CASE, nMasterid: ME } as any)).resolves.toEqual({ msg: 1, jRows: [], cTimezone: serverDefaultZone() });
    });

    it('getAccessLimits: a failed zone read leaves the list unchanged; a refusal reads no zone', async () => {
      const a = make({ zoneFails: true, sp: { success: true, data: [[{ msg: 1, jRows: [] }]] } });
      await expect(a.service.getAccessLimits({ nCaseid: CASE } as any)).resolves.toEqual({ msg: 1, jRows: [] });
      const b = make({ zone: 'UTC', sp: { success: true, data: [[{ msg: -1, value: 'Not allowed' }]] } });
      await expect(b.service.getAccessLimits({ nCaseid: CASE } as any)).resolves.toEqual({ msg: -1, value: 'Not allowed' });
      expect(b.rowQuery).not.toHaveBeenCalled();
    });

    it('the admin users list adds cTimezone to every case of every person, with one zone query', async () => {
      const page = {
        msg: 1, nTotal: 2,
        jRows: [
          { nUserid: USER, jCases: [{ nCaseid: CASE, dAccessEnd: null }, { nCaseid: CASE2, dAccessEnd: null }] },
          { nUserid: ME, jCases: [{ nCaseid: CASE, dAccessEnd: null }] },
          { nUserid: 'x', jCases: null },
        ],
      };
      const executeRef = jest.fn(async () => ({ success: true, data: [[page]] }));
      const rowQuery = jest.fn(async () => ({ success: true, data: [{ nCaseid: CASE, cZone: 'Asia/Kolkata' }, { nCaseid: CASE2, cZone: null }] }));
      const service = new AdminDashboardService({ executeRef, rowQuery } as any);
      const out = await service.getUsers({ nMasterid: ME } as any);

      expect(rowQuery).toHaveBeenCalledTimes(1);
      expect(rowQuery).toHaveBeenCalledWith(CASE_ZONE_SQL, [[CASE, CASE2]]);
      expect(out.jRows[0].jCases).toEqual([
        { nCaseid: CASE, dAccessEnd: null, cTimezone: 'Asia/Kolkata' },
        { nCaseid: CASE2, dAccessEnd: null, cTimezone: serverDefaultZone() },
      ]);
      expect(out.jRows[1].jCases[0].cTimezone).toBe('Asia/Kolkata');
      expect(out.jRows[2].jCases).toBeNull();
    });

    it('the admin users list is unchanged when the zones cannot be read', async () => {
      const page = { msg: 1, jRows: [{ nUserid: USER, jCases: [{ nCaseid: CASE }] }] };
      const executeRef = jest.fn(async () => ({ success: true, data: [[page]] }));
      const rowQuery = jest.fn(async () => ({ success: false, error: 'x' }));
      const out = await new AdminDashboardService({ executeRef, rowQuery } as any).getUsers({} as any);
      expect(out).toEqual({ msg: 1, jRows: [{ nUserid: USER, jCases: [{ nCaseid: CASE }] }] });
    });
  });

  describe('DTO', () => {
    const errors = (v: unknown) =>
      validate(plainToInstance(AccessLimitSetReq, { nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: v }), { whitelist: true, forbidNonWhitelisted: true });

    it.each(['2027-01-14', '2028-02-29', '2027-01-14T23:59:59.000Z', null])('accepts %p', async (v) => {
      expect(await errors(v)).toHaveLength(0);
    });

    it.each(['2027-02-29', '2027-02-30', '2027-13-01', '2027-1-14', '2027-01-14 ', '20270114', '2027-01-14T00:00'])('rejects %p', async (v) => {
      expect(await errors(v)).not.toHaveLength(0);
    });
  });
});
