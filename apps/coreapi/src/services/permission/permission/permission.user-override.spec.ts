import { ForbiddenException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { PermissionService } from './permission.service';
import { OWN_PERMISSIONS_REFUSAL, USER_PERMISSION_TARGET_SQL } from '../user-override-target';
import { CASE_ADMIN_TARGET_REFUSAL } from '../../team/case-admin-target';

/*
 * Individual permission changes (2026-12-08): permission/useroverride sets one permission of one person in one case to
 * 'role' (follow the role), 'allow' or 'deny'. The same target rule holds for the two older routes when they name a
 * person (updatemodule, resetpermission): never the caller themself; a Case Admin only by a super admin.
 */

const CASE = '33333333-3333-4333-8333-333333333333';
const CALLER = '11111111-1111-4111-8111-111111111111';
const MEMBER = '22222222-2222-4222-8222-222222222222';
const CASE_ADMIN = '66666666-6666-4666-8666-666666666666';
const ROLE = '44444444-4444-4444-8444-444444444444';
const BUSY = { msg: -1, value: 'Roles are being updated, try again' };

describe('PermissionService: one person\'s own permissions', () => {
    const db = { executeRef: jest.fn(), rowQuery: jest.fn() };
    const service = new PermissionService(db as unknown as DbService, {} as RedisDbService);
    const caseAdminReq = { isAdmin: false } as never;
    const superAdminReq = { isAdmin: true } as never;
    let targetRow: { bAdmin: boolean; bMember: boolean } | null;

    beforeEach(() => {
        jest.resetAllMocks();
        targetRow = { bAdmin: false, bMember: true };
        db.rowQuery.mockImplementation(async (sql: string) => (sql === USER_PERMISSION_TARGET_SQL
            ? { success: true, data: targetRow ? [targetRow] : [] }
            : { success: true, data: [{ nUserid: CASE_ADMIN }] }));
        db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Updated' }]] });
    });

    const writes = [
        ['setUserOverride', 'pm_user_override_set', (nUserid: string) => ({ nCaseid: CASE, nUserid, nPMid: 3, cState: 'deny', nMasterid: CALLER })],
        ['updateModule', 'pm_update_modules', (nUserid: string) => ({ nCaseid: CASE, nUserid, nPMid: 3, bValue: false, nMasterid: CALLER })],
        ['resetPermission', 'pm_reset_permission', (nUserid: string) => ({ nCaseid: CASE, nUserid, nMasterid: CALLER })],
    ] as const;

    describe.each(writes)('%s', (method, fn, body) => {
        const run = (b: object, req: never) => (service[method] as (b: never, r: never) => Promise<unknown>).call(service, b as never, req);

        it('refuses the caller as their own target, also a super admin, and writes nothing', async () => {
            for (const req of [caseAdminReq, superAdminReq]) {
                const call = run(body(CALLER.toUpperCase()), req);
                await expect(call).rejects.toBeInstanceOf(ForbiddenException);
                await expect(call).rejects.toMatchObject({ response: { msg: -1, value: OWN_PERMISSIONS_REFUSAL } });
            }
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('refuses a Case Admin target for a case admin, and writes nothing', async () => {
            const call = run(body(CASE_ADMIN), caseAdminReq);
            await expect(call).rejects.toMatchObject({ response: { msg: -1, value: CASE_ADMIN_TARGET_REFUSAL } });
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('refuses when the Case Admin look-up fails', async () => {
            db.rowQuery.mockImplementation(async () => ({ success: false }));
            await expect(run(body(MEMBER), caseAdminReq)).rejects.toBeInstanceOf(ForbiddenException);
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('runs the procedure for an ordinary member, and for a Case Admin when the caller is a super admin', async () => {
            await expect(run(body(MEMBER), caseAdminReq)).resolves.toEqual({ msg: 1, value: 'Updated' });
            await expect(run(body(CASE_ADMIN), superAdminReq)).resolves.toEqual({ msg: 1, value: 'Updated' });
            // resetPermission of a person also runs pm_user_catalogue_reset after it (2026-12-10f, permission.catalogue-override.spec.ts).
            const calls = db.executeRef.mock.calls.filter((c) => c[0] === fn);
            expect(calls).toHaveLength(2);
            expect(calls[1]).toEqual([fn, body(CASE_ADMIN)]);
        });

        it('answers "try again" while the roles are being updated', async () => {
            db.executeRef.mockResolvedValue({ success: false, error: { code: '55P03' } });
            await expect(run(body(MEMBER), caseAdminReq)).resolves.toEqual(BUSY);
        });
    });

    it.each([
        ['updateModule', 'pm_update_modules', { nCaseid: CASE, nRoleid: ROLE, nPMid: 3, bValue: false, nMasterid: CALLER }],
        ['resetPermission', 'pm_reset_permission', { nCaseid: CASE, nRoleid: ROLE, nMasterid: CALLER }],
    ] as const)('%s for a role (no person named) is passed on with no target look-up', async (method, fn, body) => {
        await expect((service[method] as (b: never, r: never) => Promise<unknown>).call(service, body as never, caseAdminReq)).resolves.toEqual({ msg: 1, value: 'Updated' });
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(db.executeRef).toHaveBeenCalledWith(fn, body);
    });

    // et_pm_update_modules and et_pm_reset_permission check neither the caller nor the target, so the service does:
    // a super admin's row and a person who is not in the case are refused for every caller, a super admin included.
    describe.each(writes.slice(1))('%s: the target must be a member of the case and not a super admin', (method, _fn, body) => {
        const run = (req: never) => (service[method] as (b: never, r: never) => Promise<unknown>).call(service, body(MEMBER) as never, req);

        it.each([
            ['a super admin', { bAdmin: true, bMember: true }, 'Not allowed'],
            ['a person who is not in the case', { bAdmin: false, bMember: false }, 'User not in case'],
            ['a person who does not exist', null, 'User not in case'],
        ] as const)('refuses %s and writes nothing', async (_who, row, value) => {
            targetRow = row;
            for (const req of [caseAdminReq, superAdminReq]) {
                const call = run(req);
                await expect(call).rejects.toBeInstanceOf(ForbiddenException);
                await expect(call).rejects.toMatchObject({ response: { msg: -1, value } });
            }
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('refuses when that look-up fails', async () => {
            db.rowQuery.mockImplementation(async (sql: string) => (sql === USER_PERMISSION_TARGET_SQL ? { success: false } : { success: true, data: [] }));
            await expect(run(superAdminReq)).rejects.toBeInstanceOf(ForbiddenException);
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('looks the target up with the case and the person', async () => {
            await run(superAdminReq);
            expect(db.rowQuery).toHaveBeenCalledWith(USER_PERMISSION_TARGET_SQL, [CASE, MEMBER]);
        });
    });

    it.each(writes.slice(1))('%s with a role AND a person is a role change (the procedure ignores the person): no target rule', async (method, fn, body) => {
        const both = { ...body(CALLER), nRoleid: ROLE };
        await expect((service[method] as (b: never, r: never) => Promise<unknown>).call(service, both as never, caseAdminReq)).resolves.toEqual({ msg: 1, value: 'Updated' });
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(db.executeRef).toHaveBeenCalledWith(fn, both);
    });

    it('setUserOverride passes the procedure\'s own refusal row through (a person who is not in the case)', async () => {
        db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'User not in case' }]] });
        await expect(service.setUserOverride({ nCaseid: CASE, nUserid: MEMBER, nPMid: 3, cState: 'allow', nMasterid: CALLER } as never, caseAdminReq))
            .resolves.toEqual({ msg: -1, value: 'User not in case' });
    });

    it('setUserOverride does not hand the database text to the page on a failure', async () => {
        db.executeRef.mockResolvedValue({ success: false, error: { message: 'relation "UserPermissionOverride" ...' } });
        await expect(service.setUserOverride({ nCaseid: CASE, nUserid: MEMBER, nPMid: 3, cState: 'allow', nMasterid: CALLER } as never, caseAdminReq))
            .resolves.toEqual({ msg: -1, value: 'updation failed' });
    });
});
