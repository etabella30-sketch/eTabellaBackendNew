import { ForbiddenException } from '@nestjs/common';
import { TeamSetupService } from './team-setup.service';
import { UserBuilderReq } from 'apps/coreapi/src/interfaces/team-setup.interface';
import { ACCOUNT_LOCKED, ACCOUNT_SCOPE_SQL, CASE_FIND_SQL, CASE_PEOPLE_SQL, CHANGE_USER_ROLE, PEOPLE, accountLockOf } from '../../../modules/team/people-card.middleware';
import { CASE_ADMIN_ROLE_REFUSAL, CASE_ADMIN_ROLE_SQL, KEYS_GAINED_SQL, NOT_HELD_MESSAGE, ROLE_KEYS_SQL } from '../../../modules/permission/role-grant-guard';

/**
 * People and teams card S3 (plan 2026-12-11, owner P2 (a)): what a case admin may do through userbuilder. Every change
 * needs View case and its key: a person's name, email or time zone Edit user, a password Set a user's password, a new
 * account Create new user, someone new to the case Add existing user to case, another team Move user between teams, another
 * role Change a user's role. A change to someone's account (name, email, time zone, password) is only for a member of this
 * case who is in no other case and is neither a super admin nor a case admin, whatever keys are on.
 */
const CASE = '11111111-1111-4111-8111-111111111111';
const OTHER_CASE = '22222222-2222-4222-8222-222222222222';
const CALLER = '33333333-3333-4333-8333-333333333333';
const MEMBER = '44444444-4444-4444-8444-444444444444';
const SHARED = '45454545-4545-4545-8545-454545454545';
const PEER = '46464646-4646-4646-8646-464646464646';
const OUTSIDER = '55555555-5555-4555-8555-555555555555';
const TEAM = '77777777-7777-4777-8777-777777777777';
const TEAM_2 = '78787878-7878-4878-8878-787878787878';
const ROLE = '99999999-9999-4999-8999-999999999999';
const OTHER_ROLE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_ADMIN_ROLE = '8632ee5c-e854-411c-b83d-c21656ad39ac';
const VIEW = 'case.view_case';
const CA_COPY = 'c0c0c0c0-c0c0-4c0c-8c0c-c0c0c0c0c0c0';
const K1 = 'reader.k1';
const K2 = 'reader.k2';

const row = (nUserid: string, cFname: string, more: object = {}) =>
  ({ nUserid, cFname, cLname: 'Person', cEmail: `${cFname.toLowerCase()}@example.test`, cProfile: 'pic.png', nTZid: 5, nTeamid: TEAM, nRoleid: ROLE, isAdmin: false, ...more });
const USERS: Record<string, any> = {
  [MEMBER]: row(MEMBER, 'Mia'),
  [SHARED]: row(SHARED, 'Sam'),
  [PEER]: row(PEER, 'Pat', { nRoleid: CASE_ADMIN_ROLE }),
  [OUTSIDER]: row(OUTSIDER, 'Oli', { nTeamid: null, nRoleid: null }),
};
/** TeamRelation rows per person: SHARED is also in OTHER_CASE, PEER is a Case Admin of CASE, OUTSIDER is in no case. */
const RELATIONS: Record<string, Array<{ nCaseid: string; nRoleid: string }>> = {
  [MEMBER]: [{ nCaseid: CASE, nRoleid: ROLE }],
  [SHARED]: [{ nCaseid: CASE, nRoleid: ROLE }, { nCaseid: OTHER_CASE, nRoleid: ROLE }],
  [PEER]: [{ nCaseid: CASE, nRoleid: CASE_ADMIN_ROLE }],
  [OUTSIDER]: [],
};

describe('TeamSetupService userbuilder, case admin (People card S3)', () => {
  let service: TeamSetupService;
  let executeRef: jest.Mock;
  let rowQuery: jest.Mock;
  let keys: string[];
  /** Roles and access card: the keys on for each role in CASE (et_case_role_on). */
  let roleOn: Record<string, string[]>;
  const spCalls = (name: string) => executeRef.mock.calls.filter(([sp]) => sp === name);

  beforeEach(() => {
    keys = [VIEW];
    roleOn = {};
    executeRef = jest.fn(async (sp: string, params: any) => {
      switch (sp) {
        case 'userbuilder': return { success: true, data: [[{ msg: 1, value: 'Saved', nUserid: params.nUserid ?? 'new-id' }]] };
        case 'user_team_management': return { success: true, data: [[{ msg: 1, value: 'Success' }]] };
        case 'combo_teams': return { success: true, data: [params.nCaseid === CASE ? [{ nTeamid: TEAM }, { nTeamid: TEAM_2 }] : []] };
        case 'case_user_info': return { success: true, data: [USERS[params.nUserid] ? [USERS[params.nUserid]] : []] };
        default: return { success: false, error: `unexpected ${sp}` };
      }
    });
    rowQuery = jest.fn(async (sql: string, params: any[]) => {
      if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: params[1] === CALLER && params[0] === CASE && keys.includes(params[2]) }] };
      if (sql === ACCOUNT_SCOPE_SQL) {
        const rel = RELATIONS[params[0]] ?? [];
        return { success: true, data: [{
          nOther: rel.filter((r) => r.nCaseid !== params[1]).length,
          nHere: rel.filter((r) => r.nCaseid === params[1]).length,
          nAdmin: rel.filter((r) => r.nCaseid === params[1] && r.nRoleid === params[2]).length,
        }] };
      }
      if (sql === CASE_ADMIN_ROLE_SQL) return { success: true, data: [{ bCaseAdmin: [CASE_ADMIN_ROLE, CA_COPY].includes(String(params[0]).toLowerCase()) }] };
      if (sql === ROLE_KEYS_SQL) return { success: true, data: [{ aKeys: params[0] === CASE ? roleOn[params[1]] ?? [] : [] }] };
      if (sql === KEYS_GAINED_SQL) {
        const was = params[2] ? roleOn[params[2]] ?? [] : [];
        return { success: true, data: [{ aKeys: (params[3] as string[]).filter((k) => !was.includes(k) && !keys.includes(k)) }] };
      }
      // isCaseAdmin: CALLER is the Case Admin of CASE
      return { success: true, data: params[0] === CASE && params[1] === CALLER ? [{ '?column?': 1 }] : [] };
    });
    service = new TeamSetupService({ executeRef, rowQuery } as any, { hashPassword: jest.fn(async (p: string) => `hashed:${p}`) } as any, {} as any, { forget: jest.fn() } as any);
  });

  const edit = (who: string, patch: Partial<UserBuilderReq> = {}): UserBuilderReq => {
    const u = USERS[who];
    return { nUserid: who, cFname: u.cFname, cLname: u.cLname, cEmail: u.cEmail, cPassword: '', nTZid: u.nTZid, nRoleid: u.nRoleid ?? ROLE,
      nCaseid: CASE, nTeamid: TEAM, permission: 'E', nMasterid: CALLER, ...patch } as UserBuilderReq;
  };
  async function refused(promise: Promise<unknown>) {
    const err = await promise.then(() => null, (e) => e);
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(spCalls('userbuilder')).toHaveLength(0);
    expect(spCalls('user_team_management')).toHaveLength(0);
    return err.getResponse();
  }
  const keyRefusal = (key: string) => expect.objectContaining({ msg: -1, cCode: 'permission_denied', cKey: key });

  describe('Edit user', () => {
    it('changes the name of a member whose only case is this one, keeping their picture', async () => {
      keys = [VIEW, PEOPLE.EDIT_USER];
      const res = await service.userBuilder(edit(MEMBER, { cFname: 'Maria', cProfile: 'evil.png' }), { isAdmin: false } as any);
      expect(res).toMatchObject({ msg: 1, nUserid: MEMBER });
      expect(spCalls('userbuilder')).toHaveLength(1);
      expect(spCalls('userbuilder')[0][1]).toEqual(expect.objectContaining({ nUserid: MEMBER, cFname: 'Maria', cProfile: 'pic.png', permission: 'E', nMasterid: CALLER }));
      expect(spCalls('user_team_management')).toHaveLength(1);
    });
    it('counts a time zone change as an edit', async () => {
      expect(await refused(service.userBuilder(edit(MEMBER, { nTZid: 9 }), { isAdmin: false } as any))).toEqual(keyRefusal(PEOPLE.EDIT_USER));
    });
    it('is refused without the key', async () => {
      expect(await refused(service.userBuilder(edit(MEMBER, { cEmail: 'new@example.test' as any }), { isAdmin: false } as any))).toEqual(keyRefusal(PEOPLE.EDIT_USER));
    });
    it.each([
      ['someone also in another case', SHARED, 'other_cases'],
      ['another case admin', PEER, 'case_admin'],
    ])('is refused for %s, even with the key', async (_label, who, lock) => {
      keys = [VIEW, PEOPLE.EDIT_USER, PEOPLE.SET_PASSWORD];
      const body = await refused(service.userBuilder(edit(who, { cFname: 'Renamed' }), { isAdmin: false } as any));
      expect(body).toEqual(expect.objectContaining({ msg: -1, cCode: 'account_locked', value: ACCOUNT_LOCKED[lock as keyof typeof ACCOUNT_LOCKED] }));
    });
    it('is refused for someone who is not in the case', async () => {
      keys = [VIEW, PEOPLE.EDIT_USER, PEOPLE.ADD_EXISTING];
      const body = await refused(service.userBuilder(edit(OUTSIDER, { cFname: 'Renamed' }), { isAdmin: false } as any));
      expect(body).toEqual(expect.objectContaining({ cCode: 'account_locked', value: ACCOUNT_LOCKED.not_member }));
    });
  });

  describe("Set a user's password", () => {
    it('sets it, hashed, and leaves the name, email, time zone and picture as they are', async () => {
      keys = [VIEW, PEOPLE.SET_PASSWORD];
      await service.userBuilder(edit(MEMBER, { cPassword: 'Secret#12' }), { isAdmin: false } as any);
      expect(spCalls('userbuilder')[0][1]).toEqual(expect.objectContaining({
        cPassword: 'hashed:Secret#12', cFname: 'Mia', cEmail: 'mia@example.test', nTZid: 5, cProfile: 'pic.png',
      }));
    });
    it('is refused without the key', async () => {
      keys = [VIEW, PEOPLE.EDIT_USER];
      expect(await refused(service.userBuilder(edit(MEMBER, { cPassword: 'Secret#12' }), { isAdmin: false } as any))).toEqual(keyRefusal(PEOPLE.SET_PASSWORD));
    });
    it('is refused for someone also in another case, even with the key', async () => {
      keys = [VIEW, PEOPLE.SET_PASSWORD];
      expect(await refused(service.userBuilder(edit(SHARED, { cPassword: 'Secret#12' }), { isAdmin: false } as any)))
        .toEqual(expect.objectContaining({ cCode: 'account_locked' }));
    });
  });

  describe('team and role', () => {
    it('moves a member to another team of the case with Move user between teams, without touching the account', async () => {
      keys = [VIEW, PEOPLE.MOVE_USER];
      const res = await service.userBuilder(edit(SHARED, { nTeamid: TEAM_2 }), { isAdmin: false } as any);
      expect(res).toMatchObject({ msg: 1, nTeamid: TEAM_2 });
      expect(spCalls('userbuilder')).toHaveLength(0);
      expect(spCalls('user_team_management')[0][1]).toEqual({ nUserid: SHARED, nTeamid: TEAM_2, nRoleid: ROLE, nCaseid: CASE, nMasterid: CALLER });
    });
    it('refuses a move without the key', async () => {
      expect(await refused(service.userBuilder(edit(MEMBER, { nTeamid: TEAM_2 }), { isAdmin: false } as any))).toEqual(keyRefusal(PEOPLE.MOVE_USER));
    });
    it("refuses another role without Change a user's role", async () => {
      keys = [VIEW, PEOPLE.MOVE_USER];
      expect(await refused(service.userBuilder(edit(MEMBER, { nRoleid: OTHER_ROLE }), { isAdmin: false } as any))).toEqual(keyRefusal(CHANGE_USER_ROLE));
    });
    it('adds someone new to the case with Add existing user to case', async () => {
      expect(await refused(service.userBuilder(edit(OUTSIDER), { isAdmin: false } as any))).toEqual(keyRefusal(PEOPLE.ADD_EXISTING));
      keys = [VIEW, PEOPLE.ADD_EXISTING];
      expect(await service.userBuilder(edit(OUTSIDER), { isAdmin: false } as any)).toMatchObject({ msg: 1, nUserid: OUTSIDER });
    });
    it('needs View case for a save that changes nothing', async () => {
      keys = [];
      expect(await refused(service.userBuilder(edit(MEMBER), { isAdmin: false } as any))).toEqual(keyRefusal(VIEW));
    });
  });

  describe('Create new user', () => {
    const create = (patch: Partial<UserBuilderReq> = {}) => ({
      cFname: 'Neo', cLname: 'New', cEmail: 'neo@example.test', cPassword: 'Secret#12', nTZid: 5, nRoleid: ROLE,
      nCaseid: CASE, nTeamid: TEAM, permission: 'N', nMasterid: CALLER, ...patch,
    } as UserBuilderReq);

    it('creates the account and puts it on a team of the case', async () => {
      keys = [VIEW, PEOPLE.CREATE_USER];
      const res = await service.userBuilder(create(), { isAdmin: false } as any);
      expect(res).toMatchObject({ msg: 1 });
      expect(spCalls('userbuilder')[0][1]).toEqual(expect.objectContaining({ permission: 'N', cPassword: 'hashed:Secret#12', nMasterid: CALLER }));
      expect(spCalls('user_team_management')[0][1]).toEqual(expect.objectContaining({ nTeamid: TEAM, nCaseid: CASE, nUserid: 'new-id' }));
    });
    it('is refused without the key', async () => {
      expect(await refused(service.userBuilder(create(), { isAdmin: false } as any))).toEqual(keyRefusal(PEOPLE.CREATE_USER));
    });
    it('is refused with an existing user id, or without a team of the case', async () => {
      keys = [VIEW, PEOPLE.CREATE_USER];
      await refused(service.userBuilder(create({ nUserid: MEMBER }), { isAdmin: false } as any));
      await refused(service.userBuilder(create({ nTeamid: undefined }), { isAdmin: false } as any));
      await refused(service.userBuilder(create({ nTeamid: OTHER_ROLE }), { isAdmin: false } as any));
    });
  });

  describe('the role a case admin gives (Roles and access card, owner R2)', () => {
    const caRefusal = expect.objectContaining({ msg: -1, cCode: CASE_ADMIN_ROLE_REFUSAL.cCode, message: CASE_ADMIN_ROLE_REFUSAL.message });
    const notHeld = (jKeys: string[]) => expect.objectContaining({ msg: -1, cCode: 'permission_not_held', message: NOT_HELD_MESSAGE, jKeys });
    const create = (patch: Partial<UserBuilderReq> = {}) => ({
      cFname: 'Neo', cLname: 'New', cEmail: 'neo@example.test', cPassword: 'Secret#12', nTZid: 5, nRoleid: ROLE,
      nCaseid: CASE, nTeamid: TEAM, permission: 'N', nMasterid: CALLER, ...patch,
    } as UserBuilderReq);

    it.each([CASE_ADMIN_ROLE, CASE_ADMIN_ROLE.toUpperCase(), CA_COPY])('never makes a member a case admin (%s), even with every key', async (nRoleid) => {
      keys = [VIEW, CHANGE_USER_ROLE, PEOPLE.ADD_EXISTING, PEOPLE.CREATE_USER];
      expect(await refused(service.userBuilder(edit(MEMBER, { nRoleid }), { isAdmin: false } as any))).toEqual(caRefusal);
    });
    it('never adds someone new, or creates an account, as a case admin', async () => {
      keys = [VIEW, PEOPLE.ADD_EXISTING, PEOPLE.CREATE_USER];
      expect(await refused(service.userBuilder(edit(OUTSIDER, { nRoleid: CASE_ADMIN_ROLE }), { isAdmin: false } as any))).toEqual(caRefusal);
      expect(await refused(service.userBuilder(create({ nRoleid: CA_COPY }), { isAdmin: false } as any))).toEqual(caRefusal);
    });
    it('gives another role only when the case admin holds every key it adds', async () => {
      roleOn = { [ROLE]: [K1], [OTHER_ROLE]: [K1, K2] };
      keys = [VIEW, CHANGE_USER_ROLE];
      expect(await refused(service.userBuilder(edit(MEMBER, { nRoleid: OTHER_ROLE }), { isAdmin: false } as any))).toEqual(notHeld([K2]));
      keys = [VIEW, CHANGE_USER_ROLE, K2];
      expect(await service.userBuilder(edit(MEMBER, { nRoleid: OTHER_ROLE }), { isAdmin: false } as any)).toMatchObject({ msg: 1 });
      expect(spCalls('user_team_management')[0][1]).toEqual(expect.objectContaining({ nUserid: MEMBER, nRoleid: OTHER_ROLE }));
    });
    it('counts every key of the role for someone new and for a new account', async () => {
      roleOn = { [ROLE]: [K1] };
      keys = [VIEW, PEOPLE.ADD_EXISTING, PEOPLE.CREATE_USER];
      expect(await refused(service.userBuilder(edit(OUTSIDER, { nRoleid: ROLE }), { isAdmin: false } as any))).toEqual(notHeld([K1]));
      expect(await refused(service.userBuilder(create(), { isAdmin: false } as any))).toEqual(notHeld([K1]));
    });
    it('checks no role when the role stays (a team move)', async () => {
      roleOn = { [ROLE]: [K1] };
      keys = [VIEW, PEOPLE.MOVE_USER];
      expect(await service.userBuilder(edit(SHARED, { nTeamid: TEAM_2 }), { isAdmin: false } as any)).toMatchObject({ msg: 1 });
      expect(rowQuery.mock.calls.some(([sql]) => sql === CASE_ADMIN_ROLE_SQL || sql === ROLE_KEYS_SQL)).toBe(false);
    });
    it('lets a super admin give any role, the Case Admin role included', async () => {
      expect(await service.userBuilder(edit(MEMBER, { nRoleid: CASE_ADMIN_ROLE }), { isAdmin: true } as any)).toMatchObject({ msg: 1 });
    });
  });

  describe('casePeople (GET members/people): the People page list, each person with the lock on their account', () => {
    it('answers every member with name, email, team, role and lock, and nothing about the other cases', async () => {
      const person = (nUserid: string, more: object) => ({ nUserid, cFname: 'A', cLname: 'B', cEmail: 'a@example.test', nTeamid: TEAM, nRoleid: ROLE, cRole: 'Default User', isAdmin: false, nOther: 0, bCaseAdmin: false, ...more });
      rowQuery.mockImplementationOnce(async (sql: string, params: any[]) => {
        expect(sql).toBe(CASE_PEOPLE_SQL);
        expect(params).toEqual([CASE, CASE_ADMIN_ROLE]);
        return { success: true, data: [
          person(MEMBER, {}),
          person(SHARED, { nOther: 2 }),
          person(PEER, { bCaseAdmin: true, nRoleid: CASE_ADMIN_ROLE, cRole: 'Case Admin' }),
          person(OUTSIDER, { isAdmin: true }),
        ] };
      });
      const out = await service.casePeople({ nCaseid: CASE, nMasterid: CALLER });
      expect(out.msg).toBe(1);
      expect(out.rows.map((r) => [r.nUserid, r.cLock])).toEqual([[MEMBER, null], [SHARED, 'other_cases'], [PEER, 'case_admin'], [OUTSIDER, 'super_admin']]);
      expect(out.rows[0]).toEqual({ nUserid: MEMBER, cFname: 'A', cLname: 'B', cEmail: 'a@example.test', nTeamid: TEAM, nRoleid: ROLE, cRole: 'Default User', cLock: null });
      expect(JSON.stringify(out)).not.toMatch(/nOther|isAdmin|bCaseAdmin/);
    });
    it('fails with a 500 and no database text when the read fails', async () => {
      rowQuery.mockResolvedValueOnce({ success: false, error: 'relation "UserMaster" is locked' });
      const err = await service.casePeople({ nCaseid: CASE, nMasterid: CALLER }).then(() => null, (e) => e);
      expect(err?.getStatus?.()).toBe(500);
      expect(JSON.stringify(err.getResponse())).not.toContain('UserMaster');
    });
  });

  describe('findCaseCandidate (GET members/find): Add existing user by the exact email, what Import already tells', () => {
    const found = (more: object = {}) => ({ nUserid: OUTSIDER, cFname: 'Olga', cLname: 'Out', cEmail: 'Olga.Out@Example.test', cStatus: 'A', bMember: false, ...more });

    it('answers an active person who is not in the case with their id, name and email only', async () => {
      rowQuery.mockImplementationOnce(async (sql: string, params: any[]) => {
        expect(sql).toBe(CASE_FIND_SQL);
        expect(params).toEqual(['olga.out@example.test', CASE]);
        return { success: true, data: [found()] };
      });
      const out = await service.findCaseCandidate({ nCaseid: CASE, cEmail: '  Olga.Out@Example.TEST ', nMasterid: CALLER });
      expect(out).toEqual({ msg: 1, cResult: 'found', row: { nUserid: OUTSIDER, cFname: 'Olga', cLname: 'Out', cEmail: 'Olga.Out@Example.test' } });
    });

    it.each([
      ['not_found', []],
      ['ambiguous', [found(), found({ nUserid: SHARED })]],
      ['inactive', [found({ cStatus: 'D' })]],
      ['member', [found({ bMember: true })]],
    ])('answers %s with no person', async (cResult, data) => {
      rowQuery.mockResolvedValueOnce({ success: true, data });
      const out = await service.findCaseCandidate({ nCaseid: CASE, cEmail: 'olga.out@example.test', nMasterid: CALLER });
      expect(out).toEqual({ msg: 1, cResult });
    });

    it.each(['', 'olga', 'olga@', '@example.test', 'two words@example.test', `${'a'.repeat(250)}@example.test`])(
      'refuses %j with a 400 before any read', async (cEmail) => {
        const err = await service.findCaseCandidate({ nCaseid: CASE, cEmail, nMasterid: CALLER }).then(() => null, (e) => e);
        expect(err?.getStatus?.()).toBe(400);
        expect(rowQuery).not.toHaveBeenCalled();
      });

    it('fails with a 500 and no database text when the read fails', async () => {
      rowQuery.mockResolvedValueOnce({ success: false, error: 'relation "UserMaster" is locked' });
      const err = await service.findCaseCandidate({ nCaseid: CASE, cEmail: 'olga.out@example.test', nMasterid: CALLER }).then(() => null, (e) => e);
      expect(err?.getStatus?.()).toBe(500);
      expect(JSON.stringify(err.getResponse())).not.toContain('UserMaster');
    });
  });

  describe('accountLockOf', () => {
    it.each([
      [{ isAdmin: true }, { nOther: 0, nHere: 1, nAdmin: 0 }, 'super_admin'],
      [{ isAdmin: false }, { nOther: 0, nHere: 1, nAdmin: 1 }, 'case_admin'],
      [{ isAdmin: false }, { nOther: 1, nHere: 1, nAdmin: 0 }, 'other_cases'],
      [{ isAdmin: false }, { nOther: 0, nHere: 0, nAdmin: 0 }, 'not_member'],
      [{ isAdmin: false }, null, 'unknown'],
      [{ isAdmin: false }, { nOther: 0, nHere: 1, nAdmin: 0 }, null],
    ])('%j with %j is %s', (target, scope, lock) => {
      expect(accountLockOf(target, scope)).toBe(lock);
    });
  });
});
