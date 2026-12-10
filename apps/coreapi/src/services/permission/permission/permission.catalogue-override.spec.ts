import 'reflect-metadata';
import { ForbiddenException, ValidationPipe } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { CATALOGUE_RESET_FAILED, PermissionService } from './permission.service';
import { OWN_PERMISSIONS_REFUSAL, USER_PERMISSION_TARGET_SQL } from '../user-override-target';
import { CASE_ADMIN_TARGET_REFUSAL } from '../../team/case-admin-target';
import { TEAM_IN_CASE_SQL, TEAM_NOT_IN_CASE_REFUSAL } from '../team-override-target';
import { teamCatalogueOverrideReq, teamCatalogueReq, userCatalogueOverrideReq, userCatalogueReq } from '../../../interfaces/permissions.interface';

/*
 * Person and team changes of the new permissions (2026-12-10f; plan 2026-12-10 "person dialog follows the case role
 * page"). The four routes run et_pm_user_catalogue / _set and et_pm_team_catalogue / _set; the target rules are those of
 * the legacy routes (permission/useroverride, permission/teamoverride). permission/resetpermission of one person also
 * clears these changes (owner decision D2).
 */

const CASE = '33333333-3333-4333-8333-333333333333';
const CALLER = '11111111-1111-4111-8111-111111111111';
const MEMBER = '22222222-2222-4222-8222-222222222222';
const CASE_ADMIN = '66666666-6666-4666-8666-666666666666';
const TEAM = '55555555-5555-4555-8555-555555555555';
const ROLE = '44444444-4444-4444-8444-444444444444';
const BUSY = { msg: -1, value: 'Roles are being updated, try again' };
const ROWS = [
    { cKey: 'docs.paginate', bRole: false, cTeam: null, cOverride: 'allow', bValue: true },
    { cKey: 'reader.compare_documents', bRole: true, cTeam: 'deny', cOverride: null, bValue: false },
];

describe('PermissionService: person and team changes of the new permissions', () => {
    const db = { executeRef: jest.fn(), rowQuery: jest.fn() };
    const service = new PermissionService(db as unknown as DbService, {} as RedisDbService);
    const caseAdminReq = { isAdmin: false } as never;
    const superAdminReq = { isAdmin: true } as never;
    let targetRow: { bAdmin: boolean; bMember: boolean } | null;
    let teamInCase: boolean;

    beforeEach(() => {
        jest.resetAllMocks();
        targetRow = { bAdmin: false, bMember: true };
        teamInCase = true;
        db.rowQuery.mockImplementation(async (sql: string) => {
            if (sql === USER_PERMISSION_TARGET_SQL) return { success: true, data: targetRow ? [targetRow] : [] };
            if (sql === TEAM_IN_CASE_SQL) return { success: true, data: [{ bTeam: teamInCase }] };
            return { success: true, data: [{ nUserid: CASE_ADMIN }] };
        });
    });

    describe('getUserCatalogue', () => {
        const query = { nCaseid: CASE, nUserid: MEMBER, nMasterid: CALLER };

        it('passes the query to pm_user_catalogue and returns its rows', async () => {
            db.executeRef.mockResolvedValue({ success: true, data: [ROWS] });
            await expect(service.getUserCatalogue(query)).resolves.toEqual(ROWS);
            expect(db.executeRef).toHaveBeenCalledWith('pm_user_catalogue', query);
        });

        it('returns a refusal row as one object', async () => {
            db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'User not in case' }]] });
            await expect(service.getUserCatalogue(query)).resolves.toEqual({ msg: -1, value: 'User not in case' });
        });

        it('answers "Failed to fetch" without the database text when the call fails', async () => {
            db.executeRef.mockResolvedValue({ success: false, error: 'function public.et_pm_user_catalogue(unknown, unknown) does not exist' });
            await expect(service.getUserCatalogue(query)).resolves.toEqual({ msg: -1, value: 'Failed to fetch' });
        });
    });

    describe('setUserCatalogueOverride', () => {
        const body = (nUserid: string) => ({ nCaseid: CASE, nUserid, cKey: 'docs.paginate', cState: 'deny' as const, nMasterid: CALLER });

        it('refuses the caller as their own target, also a super admin, and writes nothing', async () => {
            for (const req of [caseAdminReq, superAdminReq]) {
                const call = service.setUserCatalogueOverride(body(CALLER.toUpperCase()), req);
                await expect(call).rejects.toBeInstanceOf(ForbiddenException);
                await expect(call).rejects.toMatchObject({ response: { msg: -1, value: OWN_PERMISSIONS_REFUSAL } });
            }
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('refuses a Case Admin target for a case admin, and writes nothing', async () => {
            await expect(service.setUserCatalogueOverride(body(CASE_ADMIN), caseAdminReq))
                .rejects.toMatchObject({ response: { msg: -1, value: CASE_ADMIN_TARGET_REFUSAL } });
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('runs pm_user_catalogue_set for a member, and for a Case Admin when the caller is a super admin', async () => {
            const row = { msg: 1, value: 'Updated', nUserid: MEMBER, cKey: 'docs.paginate', cOverride: 'deny', bValue: false };
            db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
            await expect(service.setUserCatalogueOverride(body(MEMBER), caseAdminReq)).resolves.toEqual(row);
            await expect(service.setUserCatalogueOverride(body(CASE_ADMIN), superAdminReq)).resolves.toEqual(row);
            expect(db.executeRef).toHaveBeenCalledTimes(2);
            expect(db.executeRef).toHaveBeenLastCalledWith('pm_user_catalogue_set', body(CASE_ADMIN));
        });

        it('answers "try again" while the roles are being updated, and "updation failed" on any other error', async () => {
            db.executeRef.mockResolvedValue({ success: false, error: { code: '55P03' } });
            await expect(service.setUserCatalogueOverride(body(MEMBER), caseAdminReq)).resolves.toEqual(BUSY);
            db.executeRef.mockResolvedValue({ success: false, error: 'boom' });
            await expect(service.setUserCatalogueOverride(body(MEMBER), caseAdminReq)).resolves.toEqual({ msg: -1, value: 'updation failed' });
        });
    });

    describe('getTeamCatalogue', () => {
        it('checks a named team belongs to the case before the procedure', async () => {
            teamInCase = false;
            await expect(service.getTeamCatalogue({ nCaseid: CASE, nTeamid: TEAM, nMasterid: CALLER }))
                .rejects.toMatchObject({ response: { msg: -1, value: TEAM_NOT_IN_CASE_REFUSAL } });
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('lists the role of a team not created yet without a team check', async () => {
            const rows = [{ cKey: 'docs.paginate', bRole: true, cOverride: null }];
            db.executeRef.mockResolvedValue({ success: true, data: [rows] });
            const query = { nCaseid: CASE, nRoleid: ROLE, nMasterid: CALLER };
            await expect(service.getTeamCatalogue(query)).resolves.toEqual(rows);
            expect(db.rowQuery).not.toHaveBeenCalled();
            expect(db.executeRef).toHaveBeenCalledWith('pm_team_catalogue', query);
        });

        it('answers "Failed to fetch" when the call fails', async () => {
            db.executeRef.mockResolvedValue({ success: false, error: 'x' });
            await expect(service.getTeamCatalogue({ nCaseid: CASE, nTeamid: TEAM })).resolves.toEqual({ msg: -1, value: 'Failed to fetch' });
        });
    });

    describe('setTeamCatalogueOverride', () => {
        const body = { nCaseid: CASE, nTeamid: TEAM, cKey: 'docs.paginate', cState: 'allow' as const, nMasterid: CALLER };

        it('refuses a team of another case before the procedure', async () => {
            teamInCase = false;
            await expect(service.setTeamCatalogueOverride(body)).rejects.toBeInstanceOf(ForbiddenException);
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('runs pm_team_catalogue_set and returns its row; "try again" while busy', async () => {
            const row = { msg: 1, value: 'Updated', nTeamid: TEAM, cKey: 'docs.paginate', cOverride: 'allow', nMembers: 3 };
            db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
            await expect(service.setTeamCatalogueOverride(body)).resolves.toEqual(row);
            expect(db.executeRef).toHaveBeenCalledWith('pm_team_catalogue_set', body);
            db.executeRef.mockResolvedValue({ success: false, error: { code: '55P03' } });
            await expect(service.setTeamCatalogueOverride(body)).resolves.toEqual(BUSY);
        });
    });

    describe('resetPermission of one person clears the new permissions too (D2)', () => {
        const body = { nCaseid: CASE, nUserid: MEMBER, nMasterid: CALLER };
        const legacyDone = { success: true, data: [[{ msg: 1, value: 'Reset' }]] };

        it('runs pm_user_catalogue_reset after the legacy reset and answers the legacy row', async () => {
            db.executeRef.mockImplementation(async (fn: string) => (fn === 'pm_reset_permission'
                ? legacyDone : { success: true, data: [[{ msg: 1, value: 'Reset', nCleared: 2 }]] }));
            await expect(service.resetPermission(body, caseAdminReq)).resolves.toEqual({ msg: 1, value: 'Reset' });
            expect(db.executeRef.mock.calls.map((c) => c[0])).toEqual(['pm_reset_permission', 'pm_user_catalogue_reset']);
            expect(db.executeRef).toHaveBeenLastCalledWith('pm_user_catalogue_reset', { nCaseid: CASE, nUserid: MEMBER, nMasterid: CALLER });
        });

        it('does not run it when the legacy reset is refused, or for a role reset', async () => {
            db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
            await expect(service.resetPermission(body, caseAdminReq)).resolves.toEqual({ msg: -1, value: 'Not allowed' });
            db.executeRef.mockResolvedValue(legacyDone);
            await service.resetPermission({ nCaseid: CASE, nRoleid: ROLE, nMasterid: CALLER } as never, caseAdminReq);
            expect(db.executeRef.mock.calls.map((c) => c[0])).toEqual(['pm_reset_permission', 'pm_reset_permission']);
        });

        it('keeps the legacy answer when the database has no 2026-12-10f yet (function missing)', async () => {
            db.executeRef.mockImplementation(async (fn: string) => (fn === 'pm_reset_permission'
                ? legacyDone : { success: false, error: 'function public.et_pm_user_catalogue_reset(unknown, unknown) does not exist' }));
            await expect(service.resetPermission(body, caseAdminReq)).resolves.toEqual({ msg: 1, value: 'Reset' });
        });

        it('says so when the new reset fails or is refused (a retry is safe)', async () => {
            db.executeRef.mockImplementation(async (fn: string) => (fn === 'pm_reset_permission' ? legacyDone : { success: false, error: 'boom' }));
            await expect(service.resetPermission(body, caseAdminReq)).resolves.toEqual({ msg: -1, value: CATALOGUE_RESET_FAILED });
            db.executeRef.mockImplementation(async (fn: string) => (fn === 'pm_reset_permission'
                ? legacyDone : { success: true, data: [[{ msg: -1, value: 'Not allowed' }]] }));
            await expect(service.resetPermission(body, caseAdminReq)).resolves.toEqual({ msg: -1, value: CATALOGUE_RESET_FAILED });
        });
    });

    describe('request validation (the routes use the strict pipe)', () => {
        const pipe = new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true });
        const check = (metatype: unknown, value: object, type: 'body' | 'query' = 'body') =>
            pipe.transform(value, { type, metatype: metatype as never });

        it('accepts a well-formed person and team change', async () => {
            await expect(check(userCatalogueOverrideReq, { nCaseid: CASE, nUserid: MEMBER, cKey: 'docs.paginate', cState: 'deny', nMasterid: CALLER })).resolves.toBeTruthy();
            await expect(check(teamCatalogueOverrideReq, { nCaseid: CASE, nTeamid: TEAM, cKey: 'reader.compare_documents', cState: 'role' })).resolves.toBeTruthy();
            await expect(check(userCatalogueReq, { nCaseid: CASE, nUserid: MEMBER }, 'query')).resolves.toBeTruthy();
            await expect(check(teamCatalogueReq, { nCaseid: CASE, nRoleid: ROLE }, 'query')).resolves.toBeTruthy();
        });

        it.each([
            ['a key with SQL in it', { cKey: "docs.x'; drop table x;--" }],
            ['a key without a prefix', { cKey: 'paginate' }],
            ['an unknown state', { cState: 'maybe' }],
            ['a legacy module id', { nPMid: 3 }],
            ['a bad case id', { nCaseid: 'x' }],
        ])('refuses %s', async (_label, patch) => {
            await expect(check(userCatalogueOverrideReq, { nCaseid: CASE, nUserid: MEMBER, cKey: 'docs.paginate', cState: 'deny', ...patch })).rejects.toBeTruthy();
        });
    });
});
