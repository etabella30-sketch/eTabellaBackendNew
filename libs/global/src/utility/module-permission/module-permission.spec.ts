import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { ModulePermissionReader } from '@app/permissions';
import {
    ED_REFUSED_TEXT, UPLOAD_REFUSED_TEXT, assertExportAllowed, assertModuleAllowed, assertModuleAllowedInScope, assertUploadAllowed, dbModulePermissionReader,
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

describe('assertModuleAllowedInScope (the cases a gate resolved, checked after the access limit)', () => {
    it('allows when one granting case allows ED', async () => {
        const r = reader({ [CASE]: blocked, [OTHER]: open });
        await expect(assertModuleAllowedInScope(r, USER, { bAdmin: false, nCaseids: [CASE, OTHER] }, 'ED')).resolves.toBeUndefined();
    });

    it('refuses with 403 when every granting case blocks ED', async () => {
        const r = reader({ [CASE]: blocked, [OTHER]: blocked });
        const err = await assertModuleAllowedInScope(r, USER, { bAdmin: false, nCaseids: [CASE, OTHER] }, 'ED').catch((e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual({ msg: -1, value: ED_REFUSED_TEXT });
    });

    it('skips the read only when the gate said the caller is a global admin', async () => {
        const r = reader({ [CASE]: blocked });
        await expect(assertModuleAllowedInScope(r, USER, { bAdmin: true, nCaseids: [] }, 'ED')).resolves.toBeUndefined();
        await expect(assertModuleAllowedInScope(r, USER, { bAdmin: true, nCaseids: [CASE] }, 'ED')).resolves.toBeUndefined();
        expect(r.read).not.toHaveBeenCalled();
    });

    it('fails closed (503) for a non-admin with no case, instead of skipping the check', async () => {
        const r = reader({});
        const err = await assertModuleAllowedInScope(r, USER, { bAdmin: false, nCaseids: [] }, 'ED').catch((e) => e);
        expect(err).toBeInstanceOf(ServiceUnavailableException);
        expect(err.getResponse()).toEqual({ msg: -1, value: 'Try again' });
        expect(r.read).not.toHaveBeenCalled();
    });

    it('tries the fallback cases when every first case blocks, and keeps the 403 when there are none', async () => {
        const r = reader({ [CASE]: blocked, [OTHER]: open });
        const fallback = jest.fn(async () => ({ bAdmin: false, nCaseids: [OTHER] }));
        await expect(assertModuleAllowedInScope(r, USER, { bAdmin: false, nCaseids: [CASE], fallback }, 'ED')).resolves.toBeUndefined();
        const none = jest.fn(async () => null);
        const err = await assertModuleAllowedInScope(r, USER, { bAdmin: false, nCaseids: [CASE], fallback: none }, 'ED').catch((e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        const open1 = jest.fn(async () => ({ bAdmin: false, nCaseids: [OTHER] }));
        await assertModuleAllowedInScope(r, USER, { bAdmin: false, nCaseids: [OTHER], fallback: open1 }, 'ED');
        expect(open1).not.toHaveBeenCalled(); // only asked after a refusal
    });

    it('fails closed with 503 when a read fails before any case allowed', async () => {
        const err = await assertModuleAllowedInScope(reader({ [CASE]: new Error('db down'), [OTHER]: open }), USER,
            { bAdmin: false, nCaseids: [CASE, OTHER] }, 'ED').catch((e) => e);
        expect(err).toBeInstanceOf(ServiceUnavailableException);
    });
});

describe('assertExportAllowed (ED through et_pm_get_user_permission)', () => {
    it('reads ED with the reader bound to the database and refuses when blocked', async () => {
        const db = { executeRef: jest.fn(async () => ({ success: true, data: [[{ msg: 1, jPermission: ['ED'], jEnforced: ['ED'] }]] })) };
        const err = await assertExportAllowed(db, USER, { bAdmin: false, nCaseids: [CASE] }).catch((e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE, nMasterid: USER });
    });
});
describe('assertUploadAllowed (UL then UM, one read)', () => {
    const refusal = async (p: Promise<unknown>) => p.then(() => null, (e) => e);

    it('uses the owner sentence for UL and UM', () => {
        expect(UPLOAD_REFUSED_TEXT).toBe('You do not have permission to upload to this case.');
    });

    it.each([
        ['UL denied and switched on', { jPermission: ['UL'], jEnforced: ['UL'] }],
        ['UM denied and switched on', { jPermission: ['UM'], jEnforced: ['UM'] }],
        ['both denied and switched on', { jPermission: ['UL', 'UM'], jEnforced: ['UL', 'UM', 'ED'] }],
    ])('refuses with 403 and the upload sentence when %s', async (_label, row) => {
        const r = reader({ [CASE]: row });
        const e = await refusal(assertUploadAllowed(r, USER, CASE));
        expect(e).toBeInstanceOf(ForbiddenException);
        expect((e as ForbiddenException).getResponse()).toEqual({ msg: -1, value: UPLOAD_REFUSED_TEXT });
        expect(r.read).toHaveBeenCalledTimes(1);
        expect(r.read).toHaveBeenCalledWith(USER, CASE);
    });

    it.each([
        ['UL and UM denied but switched off', { jPermission: ['UL', 'UM'], jEnforced: [] }],
        ['only another module blocked', { jPermission: ['ED'], jEnforced: ['ED', 'UL', 'UM'] }],
        ['a super admin row', { jPermission: null, jEnforced: ['UL', 'UM'] }],
        ['no row', undefined],
    ])('allows when %s', async (_label, row) => {
        await expect(assertUploadAllowed(reader({ [CASE]: row }), USER, CASE)).resolves.toBeUndefined();
    });

    it('fails closed with 503 "Try again" when the read fails', async () => {
        const e = await refusal(assertUploadAllowed(reader({ [CASE]: new Error('db down') }), USER, CASE));
        expect(e).toBeInstanceOf(ServiceUnavailableException);
        expect((e as ServiceUnavailableException).getResponse()).toEqual({ msg: -1, value: 'Try again' });
    });

    it('the ED sentence is unchanged', async () => {
        const e = await refusal(assertModuleAllowed(reader({ [CASE]: blocked }), USER, CASE, 'ED'));
        expect((e as ForbiddenException).getResponse()).toEqual({ msg: -1, value: ED_REFUSED_TEXT });
    });
});
