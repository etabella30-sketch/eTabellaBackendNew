import { ForbiddenException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { PermissionService } from './permission.service';
import { OWN_PERMISSIONS_REFUSAL } from '../user-override-target';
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

    beforeEach(() => {
        jest.resetAllMocks();
        db.rowQuery.mockResolvedValue({ success: true, data: [{ nUserid: CASE_ADMIN }] });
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
            db.rowQuery.mockResolvedValue({ success: false });
            await expect(run(body(MEMBER), caseAdminReq)).rejects.toBeInstanceOf(ForbiddenException);
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('runs the procedure for an ordinary member, and for a Case Admin when the caller is a super admin', async () => {
            await expect(run(body(MEMBER), caseAdminReq)).resolves.toEqual({ msg: 1, value: 'Updated' });
            await expect(run(body(CASE_ADMIN), superAdminReq)).resolves.toEqual({ msg: 1, value: 'Updated' });
            expect(db.executeRef).toHaveBeenCalledTimes(2);
            expect(db.executeRef).toHaveBeenLastCalledWith(fn, body(CASE_ADMIN));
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
