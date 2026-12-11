import 'reflect-metadata';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';
import { UserDashboardController } from './user-dashboard.controller';
import { UserDashboardService } from '../../services/user-dashboard/user-dashboard.service';
import { endedCasesReq } from '../../interfaces/user-dashboard.interface';
import { ACTIVITY_FEED } from '../../services/user-dashboard/activity-feed.query';
import { VISIBLE_NOTIFICATIONS } from '../../modules/notifications/notifications.query';

const ID = '3aecc24a-98b8-46ca-8209-1f7a2584d679';

describe('user-dashboard/endedcases', () => {
  // Task 30 R2: the service reports ended cases only with the release switch on (off: ended-cases-switch.spec.ts).
  const saved = process.env.CASE_ACCESS_ENFORCE;
  beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE;
    else process.env.CASE_ACCESS_ENFORCE = saved;
  });
  it('the controller passes the query to the service', async () => {
    const service = { getEndedCases: jest.fn().mockResolvedValue({ msg: 1, jRows: [] }) };
    const controller = new UserDashboardController(service as any);
    await expect(controller.getEndedCases({ nMasterid: ID } as any)).resolves.toEqual({ msg: 1, jRows: [] });
    expect(service.getEndedCases).toHaveBeenCalledWith({ nMasterid: ID });
  });

  it('the service calls user_endedcases and returns the first row', async () => {
    const executeRef = jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1, jRows: [{ nCaseid: 'c' }] }]] });
    const service = new UserDashboardService({ executeRef } as any);
    await expect(service.getEndedCases({ nMasterid: ID } as any)).resolves.toEqual({ msg: 1, jRows: [{ nCaseid: 'c' }] });
    expect(executeRef).toHaveBeenCalledWith('user_endedcases', { nMasterid: ID });
  });

  it('the service answers msg -1 on a database failure', async () => {
    const service = new UserDashboardService({ executeRef: jest.fn().mockResolvedValue({ success: false, error: 'x' }) } as any);
    const out = await service.getEndedCases({ nMasterid: ID } as any);
    expect(out).toEqual({ msg: -1, value: 'Could not read the ended cases' });
  });

  it('the service answers msg -1 on an empty or missing cursor', async () => {
    for (const data of [[], [[]], undefined]) {
      const service = new UserDashboardService({ executeRef: jest.fn().mockResolvedValue({ success: true, data }) } as any);
      await expect(service.getEndedCases({ nMasterid: ID } as any)).resolves.toMatchObject({ msg: -1 });
    }
  });

  it('the query DTO takes only nMasterid', async () => {
    const check = (plain: object) => validate(plainToInstance(endedCasesReq, plain), { whitelist: true, forbidNonWhitelisted: true });
    expect(await check({ nMasterid: ID })).toHaveLength(0);
    expect(await check({ nMasterid: ID, x: 1 })).not.toHaveLength(0);
  });
});

describe('feeds skip a case where access has ended', () => {
  const membershipTests = (sql: string) => sql.match(/"cStatus"\s*=\s*'A'/g)?.length ?? 0;

  it('the activity feed adds the clause once, beside its one membership test', () => {
    expect(membershipTests(ACTIVITY_FEED)).toBe(1);
    expect(ACTIVITY_FEED.split('et_case_access_ended(')).toHaveLength(2);
    expect(ACTIVITY_FEED.split(`AND NOT public.et_case_access_ended(t."nUserid", t."nCaseid")`)).toHaveLength(2);
  });

  it('the notifications query adds the clause beside each of its two membership tests', () => {
    expect(membershipTests(VISIBLE_NOTIFICATIONS)).toBe(2);
    const count = (s: string) => VISIBLE_NOTIFICATIONS.split(s).length - 1;
    expect(count(`AND NOT public.et_case_access_ended(t."nUserid", t."nCaseid")`)).toBe(1);
    expect(count(`AND NOT public.et_case_access_ended(tr."nUserid", tr."nCaseid")`)).toBe(1);
    expect(count('et_case_access_ended(')).toBe(2);
  });
});
