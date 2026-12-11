import { ForbiddenException } from '@nestjs/common';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { TeamSetupService } from './team-setup/team-setup.service';
import { PermissionService } from '../permission/permission/permission.service';
import {
    CASE_ADMINS_OF_CASE_SQL, CASE_ADMINS_ON_TEAM_SQL, CASE_ADMINS_WITH_ROLE_SQL, CASE_ADMIN_TARGET_REFUSAL,
} from './case-admin-target';
import { CASE_TEAMS_SQL, TEAM_CASE_SQL } from './team-case-scope';
import { CASE_ADMIN_ROLE_SQL, KEYS_GAINED_SQL, ROLE_KEYS_SQL } from '../../modules/permission/role-grant-guard';

/*
 * Task 27 fix round 2, I2 (owner 2026-12-06, "Yes, block it"): only a super admin may demote, deactivate or remove a
 * Case Admin. A caller who is not a super admin is refused, before any SP runs, when the target holds the Case Admin
 * role on any team row of the case and the request would change that person's role, make their row inactive, remove
 * the row, or move them in a way that drops the role. A Case Admin acting on themselves, a super admin, and every
 * change to an ordinary member are unchanged.
 */

const CASE = '11111111-1111-4111-8111-111111111111';
const CALLER = '33333333-3333-4333-8333-333333333333'; // a Case Admin of CASE, not a super admin
const OTHER_CA = '44444444-4444-4444-8444-444444444444'; // another Case Admin of CASE
const MEMBER = '55555555-5555-4555-8555-555555555555'; // an ordinary member of CASE
const SUPER = '66666666-6666-4666-8666-666666666666';
const TEAM = '77777777-7777-4777-8777-777777777777';
const TEAM_B = '78787878-7878-4787-8787-787878787878';
const ROLE = '99999999-9999-4999-8999-999999999999'; // an ordinary role
const CA = CASE_ADMIN_ROLE_ID;

const USERS: Record<string, any> = {
    [OTHER_CA]: { nUserid: OTHER_CA, cFname: 'Cara', cLname: 'Admin', cEmail: 'cara@example.test', nTeamid: TEAM, nRoleid: CA, isAdmin: false },
    [MEMBER]: { nUserid: MEMBER, cFname: 'Mia', cLname: 'Member', cEmail: 'mia@example.test', nTeamid: TEAM, nRoleid: ROLE, isAdmin: false },
};

const asSuper = { isAdmin: true } as any;
const asCaseAdmin = { isAdmin: false } as any;

describe('Task 27 I2: only a super admin may demote, deactivate or remove a Case Admin', () => {
    let executeRef: jest.Mock;
    let rowQuery: jest.Mock;
    /** TeamRelation as the guards see it: [user, team, role]. */
    let rows: Array<[string, string, string]>;
    let lookupFails: boolean;
    let team: TeamSetupService;
    let perm: PermissionService;

    const spCalls = (name: string) => executeRef.mock.calls.filter(([sp]) => sp === name);
    const writes = () => executeRef.mock.calls.map(([sp]) => sp)
        .filter((sp) => !['combo_teams', 'case_user_info'].includes(sp));
    const isCaRow = (u: string) => rows.some(([ru, , rr]) => ru === u && rr === CA);

    async function refused(promise: Promise<unknown>) {
        const err = await promise.then(() => null, (e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual({ msg: -1, value: CASE_ADMIN_TARGET_REFUSAL });
    }

    beforeEach(() => {
        rows = [[CALLER, TEAM, CA], [OTHER_CA, TEAM, CA], [MEMBER, TEAM_B, ROLE]];
        lookupFails = false;
        executeRef = jest.fn(async (sp: string, params: any) => {
            switch (sp) {
                case 'combo_teams': return { success: true, data: [[{ nTeamid: TEAM }, { nTeamid: TEAM_B }]] };
                case 'case_user_info': return { success: true, data: [USERS[params.nUserid] ? [USERS[params.nUserid]] : []] };
                case 'userbuilder': return { success: true, data: [[{ msg: 1, value: 'Saved', nUserid: params.nUserid }]] };
                default: return { success: true, data: [[{ msg: 1, value: 'Success' }]] };
            }
        });
        rowQuery = jest.fn(async (sql: string, params: string[]) => {
            if (sql === CASE_ADMINS_OF_CASE_SQL || sql === CASE_ADMINS_ON_TEAM_SQL || sql === CASE_ADMINS_WITH_ROLE_SQL) {
                if (lookupFails) return { success: false, error: 'db down' };
                expect(params[1]).toBe(CA);
                let us = rows.filter(([u]) => isCaRow(u));
                if (sql === CASE_ADMINS_ON_TEAM_SQL) us = us.filter(([, t]) => t === params[0]);
                if (sql === CASE_ADMINS_WITH_ROLE_SQL) us = us.filter(([, , r]) => r === params[2]);
                return { success: true, data: [...new Set(us.map(([u]) => u))].map((nUserid) => ({ nUserid })) };
            }
            // Task 27 fix 3 (C1): TEAM and TEAM_B are the teams of CASE
            if (sql === TEAM_CASE_SQL) return { success: true, data: [TEAM, TEAM_B].includes(params[0]) ? [{ nCaseid: CASE }] : [] };
            if (sql === CASE_TEAMS_SQL) return { success: true, data: params[0] === CASE ? [{ nTeamid: TEAM }, { nTeamid: TEAM_B }] : [] };
            // Roles and access card (2026-12-11): only CA is the Case Admin role; ROLE adds no key the caller lacks.
            if (sql === CASE_ADMIN_ROLE_SQL) return { success: true, data: [{ bCaseAdmin: String(params[0]).toLowerCase() === CA }] };
            if (sql === ROLE_KEYS_SQL || sql === KEYS_GAINED_SQL) return { success: true, data: [{ aKeys: [] }] };
            // People card (2026-12-11): CALLER has every key on in CASE; these tests are about the Case Admin target rules.
            if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: params[0] === CASE && params[1] === CALLER }] };
            // isCaseAdmin(): CALLER is a Case Admin of CASE
            const [nCaseid, nUserid] = params;
            return { success: true, data: nCaseid === CASE && nUserid === CALLER ? [{ '?column?': 1 }] : [] };
        });
        const db = { executeRef, rowQuery } as any;
        team = new TeamSetupService(db, { hashPassword: jest.fn() } as any, { deleteValue: jest.fn() } as any, { forget: jest.fn() } as any);
        perm = new PermissionService(db, {} as any);
    });

    /** A case-admin style userbuilder edit: current name/email re-sent, team and role as given. */
    const edit = (nUserid: string, patch: any = {}) => ({
        nUserid, cFname: USERS[nUserid]?.cFname, cLname: USERS[nUserid]?.cLname, cEmail: USERS[nUserid]?.cEmail, cPassword: '',
        nTZid: 1, nCaseid: CASE, nTeamid: TEAM, permission: 'E', nMasterid: CALLER, ...patch,
    } as any);

    describe('userbuilder (role change through et_user_team_management)', () => {
        it('a Case Admin demoting another Case Admin is refused and no SP runs', async () => {
            await refused(team.userBuilder(edit(OTHER_CA, { nRoleid: ROLE }), asCaseAdmin));
            expect(spCalls('user_team_management')).toHaveLength(0);
            expect(spCalls('userbuilder')).toHaveLength(0);
        });

        it('a Case Admin moving another Case Admin to another team, role kept, is allowed (the role stays)', async () => {
            await expect(team.userBuilder(edit(OTHER_CA, { nTeamid: TEAM_B }), asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('user_team_management')[0][1]).toMatchObject({ nUserid: OTHER_CA, nTeamid: TEAM_B, nRoleid: CA });
        });

        it('re-sending the Case Admin role for another Case Admin is allowed', async () => {
            await expect(team.userBuilder(edit(OTHER_CA, { nRoleid: CA }), asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
        });

        it('fails closed: the Case Admin lookup errors -> refused, no SP', async () => {
            lookupFails = true;
            await refused(team.userBuilder(edit(OTHER_CA, { nRoleid: ROLE }), asCaseAdmin));
            expect(spCalls('user_team_management')).toHaveLength(0);
        });

        it('a super admin may demote a Case Admin', async () => {
            await expect(team.userBuilder(edit(OTHER_CA, { nRoleid: ROLE, nMasterid: SUPER }), asSuper)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('user_team_management')[0][1]).toMatchObject({ nUserid: OTHER_CA, nRoleid: ROLE });
        });

        it('a Case Admin changing an ordinary member role is unchanged', async () => {
            await expect(team.userBuilder(edit(MEMBER, { nRoleid: ROLE }), asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('user_team_management')[0][1]).toMatchObject({ nUserid: MEMBER, nRoleid: ROLE });
        });

        // Changed by the Roles and access card (owner R2 (a), 2026-12-11): giving the Case Admin role is a super
        // admin's alone; before, a case admin could make anyone a case admin through this route (gap G2).
        it('a Case Admin promoting an ordinary member to Case Admin is refused and no SP runs', async () => {
            const err = await team.userBuilder(edit(MEMBER, { nRoleid: CA }), asCaseAdmin).then(() => null, (e) => e);
            expect(err).toBeInstanceOf(ForbiddenException);
            expect(err.getResponse()).toEqual(expect.objectContaining({ msg: -1, cCode: 'case_admin_role' }));
            expect(spCalls('user_team_management')).toHaveLength(0);
            expect(spCalls('userbuilder')).toHaveLength(0);
        });

        it('a super admin may promote an ordinary member to Case Admin', async () => {
            await expect(team.userBuilder(edit(MEMBER, { nRoleid: CA, nMasterid: SUPER }), asSuper)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('user_team_management')[0][1]).toMatchObject({ nUserid: MEMBER, nRoleid: CA });
        });
    });

    describe('assignteam (et_admin_case_teamsetup: a member missing from jUsers is removed)', () => {
        const all = [{ u: CALLER, t: TEAM }, { u: OTHER_CA, t: TEAM }, { u: MEMBER, t: TEAM_B }];
        const without = (id: string) => all.filter((p) => p.u !== id);

        it('a Case Admin removing another Case Admin is refused and no SP runs', async () => {
            await refused(team.teamAssignment({ nCaseid: CASE, jUsers: without(OTHER_CA), nMasterid: CALLER } as any, asCaseAdmin));
            expect(writes()).toEqual([]);
        });

        it('a Case Admin moving another Case Admin to another team is allowed (et_admin_case_teamsetup keeps the role)', async () => {
            const jUsers = all.map((p) => (p.u === OTHER_CA ? { ...p, t: TEAM_B } : p));
            await expect(team.teamAssignment({ nCaseid: CASE, jUsers, nMasterid: CALLER } as any, asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('admin_case_teamsetup')).toHaveLength(1);
        });

        it('a super admin may remove a Case Admin', async () => {
            await expect(team.teamAssignment({ nCaseid: CASE, jUsers: without(OTHER_CA), nMasterid: SUPER } as any, asSuper)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('admin_case_teamsetup')).toHaveLength(1);
        });

        it('a Case Admin removing an ordinary member is unchanged', async () => {
            await expect(team.teamAssignment({ nCaseid: CASE, jUsers: without(MEMBER), nMasterid: CALLER } as any, asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('admin_case_teamsetup')).toHaveLength(1);
        });

        it('a Case Admin removing themselves is unchanged (today the row goes)', async () => {
            await expect(team.teamAssignment({ nCaseid: CASE, jUsers: without(CALLER), nMasterid: CALLER } as any, asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('admin_case_teamsetup')).toHaveLength(1);
        });

        // Fix 3 (I1): ids are no longer compared case-insensitively (the SP matches them as text); that case is in
        // team-case-scope.spec.ts. These ids have no hex letters, so the old toUpperCase() changed nothing.
        it('reads a jUsers string as the SP does', async () => {
            const jUsers = JSON.stringify(all);
            await expect(team.teamAssignment({ nCaseid: CASE, jUsers, nMasterid: CALLER } as any, asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            await refused(team.teamAssignment({ nCaseid: CASE, jUsers: JSON.stringify(without(OTHER_CA)), nMasterid: CALLER } as any, asCaseAdmin));
        });

        it('no request context counts as not a super admin', async () => {
            await refused(team.teamAssignment({ nCaseid: CASE, jUsers: without(OTHER_CA), nMasterid: CALLER } as any, undefined as any));
        });
    });

    describe('teamdelete (et_teambuilder D removes every row of the team)', () => {
        it('a Case Admin deleting a team that holds another Case Admin is refused and no SP runs', async () => {
            await refused(team.deleteTeam({ nTeamid: TEAM, nMasterid: CALLER } as any, asCaseAdmin));
            expect(writes()).toEqual([]);
        });

        it('a Case Admin deleting a team with ordinary members only is unchanged', async () => {
            await expect(team.deleteTeam({ nTeamid: TEAM_B, nMasterid: CALLER } as any, asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('teambuilder')).toHaveLength(1);
        });

        it('a Case Admin deleting a team where they are the only Case Admin is unchanged', async () => {
            rows = [[CALLER, TEAM, CA], [OTHER_CA, TEAM_B, CA]];
            await expect(team.deleteTeam({ nTeamid: TEAM, nMasterid: CALLER } as any, asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
        });

        it('a super admin may delete a team that holds Case Admins', async () => {
            await expect(team.deleteTeam({ nTeamid: TEAM, nMasterid: SUPER } as any, asSuper)).resolves.toMatchObject({ msg: 1 });
        });
    });

    describe('permission/usermanage (et_pm_user_statusmanage: one person in one case)', () => {
        const status = (nUserid: string, cStatus: string, nMasterid = CALLER) => ({ nCaseid: CASE, nUserid, cStatus, nMasterid } as any);

        it('a Case Admin deactivating another Case Admin is refused and no SP runs', async () => {
            await refused(perm.updateUserStatus(status(OTHER_CA, 'I'), asCaseAdmin));
            expect(writes()).toEqual([]);
        });

        it('a Case Admin re-activating another Case Admin is allowed', async () => {
            await expect(perm.updateUserStatus(status(OTHER_CA, 'A'), asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
        });

        it('a super admin may deactivate a Case Admin', async () => {
            await expect(perm.updateUserStatus(status(OTHER_CA, 'I', SUPER), asSuper)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('pm_user_statusmanage')).toHaveLength(1);
        });

        it('a Case Admin deactivating an ordinary member, or themselves, is unchanged', async () => {
            await expect(perm.updateUserStatus(status(MEMBER, 'I'), asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            await expect(perm.updateUserStatus(status(CALLER, 'I'), asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('pm_user_statusmanage')).toHaveLength(2);
        });
    });

    describe('permission/rolestatus (et_pm_role_statusmanage: everyone holding a role in the case)', () => {
        const status = (nRoleid: string, cStatus: string, nMasterid = CALLER) => ({ nCaseid: CASE, nRoleid, cStatus, nMasterid } as any);

        it('a Case Admin deactivating the Case Admin role (another Case Admin holds it) is refused', async () => {
            await refused(perm.updateStatus(status(CA, 'I'), asCaseAdmin));
            expect(writes()).toEqual([]);
        });

        it('a super admin may deactivate the Case Admin role', async () => {
            await expect(perm.updateStatus(status(CA, 'I', SUPER), asSuper)).resolves.toEqual({ msg: 1, value: 'Updated' });
        });

        it('a Case Admin deactivating an ordinary role is unchanged', async () => {
            await expect(perm.updateStatus(status(ROLE, 'I'), asCaseAdmin)).resolves.toEqual({ msg: 1, value: 'Updated' });
            expect(spCalls('pm_role_statusmanage')).toHaveLength(1);
        });

        it('a Case Admin re-activating a role is unchanged', async () => {
            await expect(perm.updateStatus(status(CA, 'A'), asCaseAdmin)).resolves.toEqual({ msg: 1, value: 'Updated' });
        });
    });
});
