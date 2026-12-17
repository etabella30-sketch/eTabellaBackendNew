import { ForbiddenException } from '@nestjs/common';
import { assertUserOverrideTarget, OWN_PERMISSIONS_REFUSAL } from './user-override-target';
import { CASE_ADMIN_TARGET_REFUSAL } from '../team/case-admin-target';

/**
 * Who may have their own permissions in a case changed (individual permission changes, 2026-12-08): never the caller
 * themself; a Case Admin of the case only by a super admin (the rule of the access limit and of team changes).
 */
describe('assertUserOverrideTarget', () => {
    const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const CALLER = '11111111-1111-4111-8111-111111111111';
    const MEMBER = '22222222-2222-4222-8222-222222222222';
    const CASE_ADMIN = '33333333-3333-4333-8333-333333333333';

    const db = (admins: string[] | 'fail' | 'throw' = [CASE_ADMIN]) => ({
        rowQuery: jest.fn(async () => {
            if (admins === 'throw') throw new Error('down');
            if (admins === 'fail') return { success: false };
            return { success: true, data: admins.map((nUserid) => ({ nUserid })) };
        }),
    });
    const superAdmin = { isAdmin: true };
    const caseAdmin = { isAdmin: false };

    it('refuses the caller as their own target, in any letter case, before any look-up (T23)', async () => {
        const d = db();
        for (const req of [caseAdmin, superAdmin]) {
            const call = assertUserOverrideTarget(d as never, req, CASE, CALLER.toUpperCase(), CALLER);
            await expect(call).rejects.toBeInstanceOf(ForbiddenException);
            await expect(call).rejects.toMatchObject({ response: { msg: -1, value: OWN_PERMISSIONS_REFUSAL } });
        }
        expect(d.rowQuery).not.toHaveBeenCalled();
    });

    it('refuses a Case Admin target when the caller is not a super admin (T22)', async () => {
        const call = assertUserOverrideTarget(db() as never, caseAdmin, CASE, CASE_ADMIN, CALLER);
        await expect(call).rejects.toBeInstanceOf(ForbiddenException);
        await expect(call).rejects.toMatchObject({ response: { msg: -1, value: CASE_ADMIN_TARGET_REFUSAL } });
    });

    it('lets a super admin change a Case Admin, without the look-up', async () => {
        const d = db();
        await expect(assertUserOverrideTarget(d as never, superAdmin, CASE, CASE_ADMIN, CALLER)).resolves.toBeUndefined();
        expect(d.rowQuery).not.toHaveBeenCalled();
    });

    it('lets a case admin change an ordinary member', async () => {
        await expect(assertUserOverrideTarget(db() as never, caseAdmin, CASE, MEMBER, CALLER)).resolves.toBeUndefined();
    });

    it.each(['fail', 'throw'] as const)('fails closed when the Case Admin look-up %ss', async (mode) => {
        await expect(assertUserOverrideTarget(db(mode) as never, caseAdmin, CASE, MEMBER, CALLER)).rejects.toBeInstanceOf(ForbiddenException);
    });

    it('refuses when the caller is unknown', async () => {
        await expect(assertUserOverrideTarget(db() as never, caseAdmin, CASE, MEMBER, undefined)).rejects.toBeInstanceOf(ForbiddenException);
    });
});
