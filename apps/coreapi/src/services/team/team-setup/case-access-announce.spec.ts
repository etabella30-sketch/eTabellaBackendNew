import { CASE_ACCESS_CHANGED_TOPIC } from '@app/global/case-access';
import { TeamSetupService } from './team-setup.service';
import { PermissionService } from '../../permission/permission/permission.service';
import { TEAM_CASE_SQL } from '../team-case-scope';

/*
 * Task 24: every coreapi write that can take a person's case access away tells the socket servers to re-check that
 * person's open live rooms now (CASE-ACCESS-CHANGED {nCaseid, userIds}; [] = everyone, null case = any case). It is a
 * hint only: the servers re-check against the database. A failed write announces nothing; a Kafka failure (or no
 * Kafka at all) never changes the answer of the request.
 */

const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const USER = '11111111-1111-4111-8111-111111111111';
const ADMIN = '99999999-9999-4999-8999-999999999999';
const TEAM = '77777777-7777-4777-8777-777777777777';
const ROLE = '88888888-8888-4888-8888-888888888888';

const ok = (row: any = { msg: 1, value: 'ok' }) => ({ success: true, data: [[row]] });
const failed = { success: false, error: 'x' };

function kafkaOk() {
  return { sendMessage: jest.fn().mockResolvedValue(true) };
}
function announced(kafka: any) {
  return kafka.sendMessage.mock.calls.filter((c: any[]) => c[0] === CASE_ACCESS_CHANGED_TOPIC).map((c: any[]) => c[1]);
}

// Task 27 I2: the Case Admin target lookup (rowQuery) finds no Case Admin, so these writes run as before.
// Task 27 fix 3 (C1): TEAM is a team of CASE (teamdelete looks up the team's case).
const noCaseAdmins = () => jest.fn(async (sql: string) =>
  (sql === TEAM_CASE_SQL ? { success: true, data: [{ nCaseid: CASE }] } : { success: true, data: [] }));

function team(executeRef: jest.Mock, kafka?: any) {
  const gate = { forget: jest.fn() };
  return new TeamSetupService({ executeRef, rowQuery: noCaseAdmins() } as any, { hashPassword: jest.fn(async (p: string) => `h:${p}`) } as any,
    { deleteValue: jest.fn() } as any, gate as any, kafka);
}
function perm(executeRef: jest.Mock, kafka?: any) {
  return new PermissionService({ executeRef, rowQuery: noCaseAdmins() } as any, {} as any, kafka);
}

beforeAll(() => jest.spyOn(console, 'log').mockImplementation(() => { }));
afterAll(() => jest.restoreAllMocks());

describe('coreapi announces CASE-ACCESS-CHANGED after writes that can end access (Task 24)', () => {
  it('permission/usermanage (one person in one case)', async () => {
    const kafka = kafkaOk();
    const svc = perm(jest.fn().mockResolvedValue(ok()), kafka);
    await expect(svc.updateUserStatus({ nCaseid: CASE, nUserid: USER, cStatus: 'I', nMasterid: ADMIN } as any)).resolves.toEqual({ msg: 1, value: 'ok' });
    expect(announced(kafka)).toEqual([{ nCaseid: CASE, userIds: [USER] }]);
  });

  it('permission/rolestatus (everyone holding the role in the case)', async () => {
    const kafka = kafkaOk();
    const svc = perm(jest.fn().mockResolvedValue(ok()), kafka);
    await expect(svc.updateStatus({ nCaseid: CASE, nRoleid: ROLE, cStatus: 'I', nMasterid: ADMIN } as any)).resolves.toEqual({ msg: 1, value: 'Updated' });
    expect(announced(kafka)).toEqual([{ nCaseid: CASE, userIds: [] }]);
  });

  it('team-setup/assignteam (the case team set is replaced)', async () => {
    const kafka = kafkaOk();
    const svc = team(jest.fn().mockResolvedValue(ok()), kafka);
    await svc.teamAssignment({ nCaseid: CASE, jUsers: [], nMasterid: ADMIN } as any);
    expect(announced(kafka)).toEqual([{ nCaseid: CASE, userIds: [] }]);
  });

  it('team-setup/teamdelete (the request names no case: any case, everyone)', async () => {
    const kafka = kafkaOk();
    const svc = team(jest.fn().mockResolvedValue(ok()), kafka);
    await svc.deleteTeam({ nTeamid: TEAM, nMasterid: ADMIN } as any);
    expect(announced(kafka)).toEqual([{ nCaseid: null, userIds: [] }]);
  });

  it('team-setup/userbuilder with a team step (global admin) and the case-admin team change', async () => {
    const kafka = kafkaOk();
    const executeRef = jest.fn().mockResolvedValue(ok({ msg: 1, value: 'ok', nUserid: USER }));
    const svc = team(executeRef, kafka);
    await svc.userBuilder({ permission: 'E', nUserid: USER, nTeamid: TEAM, nCaseid: CASE, nMasterid: ADMIN } as any, { isAdmin: true } as any);
    expect(announced(kafka)).toEqual([{ nCaseid: CASE, userIds: [USER] }]);

    kafka.sendMessage.mockClear();
    jest.spyOn(svc as any, 'resolveUserBuilderAccess').mockResolvedValue({ access: 'case-admin', target: { nRoleid: ROLE } });
    await svc.userBuilder({ permission: 'E', nUserid: USER, nTeamid: TEAM, nCaseid: CASE, nMasterid: ADMIN } as any, {} as any);
    expect(announced(kafka)).toEqual([{ nCaseid: CASE, userIds: [USER] }]);
  });

  it('a profile save with no team step announces nothing', async () => {
    const kafka = kafkaOk();
    const svc = team(jest.fn().mockResolvedValue(ok({ msg: 1, value: 'ok', nUserid: USER })), kafka);
    await svc.userBuilder({ permission: 'E', nUserid: USER, nMasterid: USER } as any, {} as any);
    expect(announced(kafka)).toEqual([]);
  });

  it('team-setup/userdelete (the person, in every case)', async () => {
    const kafka = kafkaOk();
    const svc = team(jest.fn().mockResolvedValue(ok()), kafka);
    await svc.deleteUser({ nUserid: USER, permission: 'D', nMasterid: ADMIN } as any, { isAdmin: true } as any);
    expect(announced(kafka)).toEqual([{ nCaseid: null, userIds: [USER] }]);
  });

  it('team-setup/accesslimit: only a saved limit (msg 1) announces', async () => {
    const kafka = kafkaOk();
    const executeRef = jest.fn().mockResolvedValue(ok({ msg: 1, value: 'Saved' }));
    const svc = team(executeRef, kafka);
    await svc.setAccessLimit({ nCaseid: CASE, nUserid: USER, dAccessEnd: '2020-01-01T00:00:00.000Z', nMasterid: ADMIN } as any);
    expect(announced(kafka)).toEqual([{ nCaseid: CASE, userIds: [USER] }]);
    kafka.sendMessage.mockClear();
    executeRef.mockResolvedValue(ok({ msg: -1, value: 'Not a member' }));
    await svc.setAccessLimit({ nCaseid: CASE, nUserid: USER, dAccessEnd: null, nMasterid: ADMIN } as any);
    expect(announced(kafka)).toEqual([]);
  });

  it('a failed write announces nothing', async () => {
    const kafka = kafkaOk();
    const t = team(jest.fn().mockResolvedValue(failed), kafka);
    const p = perm(jest.fn().mockResolvedValue(failed), kafka);
    await p.updateUserStatus({ nCaseid: CASE, nUserid: USER, cStatus: 'I' } as any);
    await p.updateStatus({ nCaseid: CASE, nRoleid: ROLE, cStatus: 'I' } as any);
    await t.teamAssignment({ nCaseid: CASE, jUsers: [] } as any);
    await t.deleteTeam({ nTeamid: TEAM } as any);
    await t.deleteUser({ nUserid: USER, permission: 'D' } as any, { isAdmin: true } as any);
    await t.setAccessLimit({ nCaseid: CASE, nUserid: USER, dAccessEnd: null } as any);
    expect(announced(kafka)).toEqual([]);
  });

  it('Kafka down or absent: every request answers exactly as before', async () => {
    const down = { sendMessage: jest.fn().mockRejectedValue(new Error('broker down')) };
    for (const kafka of [down, undefined]) {
      const p = perm(jest.fn().mockResolvedValue(ok()), kafka);
      await expect(p.updateUserStatus({ nCaseid: CASE, nUserid: USER, cStatus: 'I' } as any)).resolves.toEqual({ msg: 1, value: 'ok' });
      await expect(p.updateStatus({ nCaseid: CASE, nRoleid: ROLE, cStatus: 'I' } as any)).resolves.toEqual({ msg: 1, value: 'Updated' });
      const t = team(jest.fn().mockResolvedValue(ok()), kafka);
      await expect(t.deleteTeam({ nTeamid: TEAM } as any)).resolves.toEqual({ msg: 1, value: 'ok' });
      await expect(t.setAccessLimit({ nCaseid: CASE, nUserid: USER, dAccessEnd: null } as any)).resolves.toEqual({ msg: 1, value: 'ok' });
    }
  });
});
