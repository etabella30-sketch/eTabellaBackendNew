import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { ModulePermissionReader } from '@app/permissions';
import {
    ED_REFUSED_TEXT, assertModuleAllowed, assertModuleAllowedInSomeCase, dbModulePermissionReader,
} from './module-permission';

const USER = '10000000-0000-4000-8000-000000000001';
const CASE = '20000000-0000-4000-8000-000000000001';
const OTHER = '20000000-0000-4000-8000-000000000002';

const reader = (rows: Record<string, any>): ModulePermissionReader & { read: jest.Mock } => ({
    read: jest.fn(async (_u: string, c: string) => {
        const row = rows[c];
        if (row instanceof Error) throw row;
        return row ?? null;
    }),
});
const blocked = { jPermission: ['ED'], jEnforced: ['ED'] };
const open = { jPermission: ['ED'], jEnforced: [] };

beforeAll(() => jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined));
afterAll(() => jest.restoreAllMocks());

describe('dbModulePermissionReader (et_pm_get_user_permission)', () => {
    it('calls pm_get_user_permission with the case and the user, as coreapi permission.service does', async () => {
        const db = { executeRef: jest.fn(async () => ({ success: true, data: [[{ msg: 1, jPermission: ['ED'], jEnforced: ['ED', 'PT'] }]] })) };
        const row = await dbModulePermissionReader(db).read(USER, CASE);
        expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE, nMasterid: USER });
        expect(row).toEqual({ jPermission: ['ED'], jEnforced: ['ED', 'PT'] });
    });

    it('maps a super admin row (jPermission null) and a row without jEnforced', async () => {
        const db = { executeRef: jest.fn(async () => ({ success: true, data: [[{ msg: 1, jPermission: null }]] })) };
        expect(await dbModulePermissionReader(db).read(USER, CASE)).toEqual({ jPermission: null, jEnforced: [] });
    });

    it('answers null when the procedure returned no row', async () => {
        const db = { executeRef: jest.fn(async () => ({ success: true, data: [] })) };
        expect(await dbModulePermissionReader(db).read(USER, CASE)).toBeNull();
    });

    it('throws when the read failed or the call threw', async () => {
        const failed = { executeRef: jest.fn(async () => ({ success: false, error: 'db down' })) };
        await expect(dbModulePermissionReader(failed).read(USER, CASE)).rejects.toThrow();
        const thrown = { executeRef: jest.fn(async () => { throw new Error('socket closed'); }) };
        await expect(dbModulePermissionReader(thrown).read(USER, CASE)).rejects.toThrow('socket closed');
    });
});

describe('assertModuleAllowed', () => {
    it('refuses with 403 and the owner sentence when ED is denied and switched on', async () => {
        const r = reader({ [CASE]: blocked });
        const err = await assertModuleAllowed(r, USER, CASE, 'ED').catch((e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual({ msg: -1, value: 'You do not have permission to export or download from this case.' });
        expect(ED_REFUSED_TEXT).toBe('You do not have permission to export or download from this case.');
        expect(r.read).toHaveBeenCalledWith(USER, CASE);
    });

    it('allows when the switch is off, when ED is not denied, for a super admin and with no row', async () => {
        for (const row of [open, { jPermission: ['PT'], jEnforced: ['ED', 'PT'] }, { jPermission: null, jEnforced: ['ED'] }, null]) {
            await expect(assertModuleAllowed(reader({ [CASE]: row }), USER, CASE, 'ED')).resolves.toBeUndefined();
        }
    });

    it('fails closed with 503 "Try again" when the read fails', async () => {
        const err = await assertModuleAllowed(reader({ [CASE]: new Error('db down') }), USER, CASE, 'ED').catch((e) => e);
        expect(err).toBeInstanceOf(ServiceUnavailableException);
        expect(err.getResponse()).toEqual({ msg: -1, value: 'Try again' });
    });
});

describe('assertModuleAllowedInSomeCase (a file several cases may grant)', () => {
    it('allows when one granting case allows ED', async () => {
        const r = reader({ [CASE]: blocked, [OTHER]: open });
        await expect(assertModuleAllowedInSomeCase(r, USER, [CASE, OTHER], 'ED')).resolves.toBeUndefined();
    });

    it('refuses with 403 when every granting case blocks ED', async () => {
        const r = reader({ [CASE]: blocked, [OTHER]: blocked });
        const err = await assertModuleAllowedInSomeCase(r, USER, [CASE, OTHER], 'ED').catch((e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual({ msg: -1, value: ED_REFUSED_TEXT });
    });

    it('reads nothing when no case restricts (access came from the global admin rule)', async () => {
        const r = reader({});
        await expect(assertModuleAllowedInSomeCase(r, USER, [], 'ED')).resolves.toBeUndefined();
        expect(r.read).not.toHaveBeenCalled();
    });

    it('fails closed with 503 when a read fails before any case allowed', async () => {
        const err = await assertModuleAllowedInSomeCase(reader({ [CASE]: new Error('db down'), [OTHER]: open }), USER, [CASE, OTHER], 'ED')
            .catch((e) => e);
        expect(err).toBeInstanceOf(ServiceUnavailableException);
    });
});
