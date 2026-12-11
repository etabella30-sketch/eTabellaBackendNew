import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { PermissionService } from './permission.service';

/*
 * The role catalogue routes (2026-12-09, role creation flow): et_pm_catalogue, et_global_role_detail,
 * et_global_role_coverage and et_global_role_save, called through db.executeRef without their et_ prefix. No database:
 * executeRef is mocked, as in permission.service.spec.ts.
 */

const ADMIN = '11111111-1111-4111-8111-111111111111';
const ROLE = '44444444-4444-4444-8444-444444444444';
const COPY = '55555555-5555-4555-8555-555555555555';
const FAILED = { msg: -1, value: 'Failed' };
const BUSY = { msg: -1, value: 'Roles are being updated, try again' };

describe('PermissionService role catalogue', () => {
  const db = { executeRef: jest.fn() };
  const service = new PermissionService(db as unknown as DbService, {} as RedisDbService);

  beforeEach(() => jest.resetAllMocks());

  const expectNoDbText = (res: unknown) => {
    expect(res).toEqual(FAILED);
    expect(res).not.toHaveProperty('error');
  };

  describe('getCatalogue (GET permission/catalogue)', () => {
    const rows = [
      { cKey: 'case.view_case', cHeading: 'Case', cGroup: 'Access', cLabel: 'View case', bSensitive: false, nOrder: 1, nPMid: 3 },
      { cKey: 'exp.marked_pdf', cHeading: 'Export', cGroup: 'Files', cLabel: 'Export annotated PDF', bSensitive: true, nOrder: 2, nPMid: null },
    ];

    it('calls pm_catalogue with the caller only and returns the rows', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [rows] });
      await expect(service.getCatalogue({ nMasterid: ADMIN, nCaseid: ROLE } as never)).resolves.toEqual(rows);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('pm_catalogue', { nMasterid: ADMIN });
      expect(db.executeRef.mock.calls[0][1]).not.toHaveProperty('nCaseid');
    });

    it('answers { msg: -1, value } when the first row is a refusal', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
      await expect(service.getCatalogue({ nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Not allowed' });
    });

    it('answers Failed (never the database text) when the call fails', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'relation "PermissionCatalogue" does not exist' });
      expectNoDbText(await service.getCatalogue({ nMasterid: ADMIN }));
    });
  });

  describe('getGlobalRoleDetail (GET permission/globalrole/detail)', () => {
    const row = {
      msg: 1, value: 'Detail', nRoleid: ROLE, cRole: 'Paralegal', bDefault: false, nBaseRoleid: COPY, cPurpose: 'Prepares bundles',
      cAppliesTo: 'case', nBasedOnRoleid: COPY, jOn: ['case.view_case'], cVersion: '4.2',
    };

    it('passes nRoleid and nMasterid and returns the one row', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      await expect(service.getGlobalRoleDetail({ nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledWith('global_role_detail', { nRoleid: ROLE, nMasterid: ADMIN });
    });

    it('passes a refusal row on as it came', async () => {
      const refusal = { msg: -1, value: 'Role not found', nRoleid: ROLE, cRole: null, jOn: null, cVersion: null };
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.getGlobalRoleDetail({ nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual(refusal);
    });

    it('answers Failed (never the database text) when the call fails', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'relation "RoleDetail" does not exist' });
      expectNoDbText(await service.getGlobalRoleDetail({ nRoleid: ROLE, nMasterid: ADMIN }));
    });
  });

  describe('getGlobalRoleCoverage (GET permission/globalroles/coverage)', () => {
    const rows = [{ nRoleid: ROLE, cHeading: 'Case', nOn: 12 }, { nRoleid: COPY, cHeading: 'Export', nOn: 3 }];

    it('returns the rows and sends the caller only', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [rows] });
      await expect(service.getGlobalRoleCoverage({ nMasterid: ADMIN })).resolves.toEqual(rows);
      expect(db.executeRef).toHaveBeenCalledWith('global_role_coverage', { nMasterid: ADMIN });
    });

    it('a refusal row becomes { msg: -1, value }', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
      await expect(service.getGlobalRoleCoverage({ nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Not allowed' });
    });

    it('answers Failed (never the database text) when the call fails', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'boom' });
      expectNoDbText(await service.getGlobalRoleCoverage({ nMasterid: ADMIN }));
    });
  });

  describe('saveGlobalRole (POST permission/globalrole/save)', () => {
    const body = {
      nRoleid: ROLE, cRole: 'Paralegal', nBasedOnRoleid: null as string | null, jOn: ['case.view_case', 'exp.marked_pdf'],
      cPurpose: 'Prepares bundles', cAppliesTo: 'case' as const, cVersion: '4.2', nMasterid: ADMIN,
    };

    const sent = () => db.executeRef.mock.calls[0][1];

    it('a full edit passes exactly the eight keys, and drops any other body key', async () => {
      const row = { msg: 1, value: 'Saved', nRoleid: ROLE, cVersion: '4.3' };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      await expect(service.saveGlobalRole({ ...body, extra: 'x' } as never)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef.mock.calls[0][0]).toBe('global_role_save');
      expect(sent()).toStrictEqual({
        nRoleid: ROLE, cRole: 'Paralegal', nBasedOnRoleid: null, jOn: ['case.view_case', 'exp.marked_pdf'],
        cPurpose: 'Prepares bundles', cAppliesTo: 'case', cVersion: '4.2', nMasterid: ADMIN,
      });
    });

    it('an edit with only nRoleid, jOn and cVersion sends no c key at all (QueryBuilder would turn a present one into "")', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Saved' }]] });
      await service.saveGlobalRole({ nRoleid: ROLE, jOn: ['case.view_case'], cVersion: '4.2', nMasterid: ADMIN });
      expect(sent()).toStrictEqual({ nRoleid: ROLE, jOn: ['case.view_case'], cVersion: '4.2', nMasterid: ADMIN });
      for (const key of ['cRole', 'cPurpose', 'cAppliesTo', 'nBasedOnRoleid']) {
        expect(sent()).not.toHaveProperty(key);
      }
    });

    it('drops c keys that are null or empty, and nRoleid when null', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Saved' }]] });
      await service.saveGlobalRole({ nRoleid: null, cRole: '', cPurpose: null, cAppliesTo: null, cVersion: '', jOn: [], nMasterid: ADMIN } as never);
      expect(sent()).toStrictEqual({ jOn: [], nMasterid: ADMIN });
    });

    it('a Blank create keeps nBasedOnRoleid null present and sends no nRoleid or cVersion', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Saved' }]] });
      await service.saveGlobalRole({ cRole: 'Blank role', nBasedOnRoleid: null, jOn: [], cAppliesTo: 'teams', nMasterid: ADMIN });
      expect(sent()).toStrictEqual({ cRole: 'Blank role', nBasedOnRoleid: null, jOn: [], cAppliesTo: 'teams', nMasterid: ADMIN });
      expect(sent().nBasedOnRoleid).toBeNull();
      expect(sent()).not.toHaveProperty('nRoleid');
      expect(sent()).not.toHaveProperty('cVersion');
    });

    it('passes a refusal row on as it came', async () => {
      const refusal = { msg: -1, value: 'Changed since you opened it', nRoleid: ROLE, cVersion: '4.9' };
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.saveGlobalRole(body)).resolves.toEqual(refusal);
    });

    it('answers "Roles are being updated, try again" when the call fails with 55P03 (its message, and the error code)', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'Roles are being updated, try again' });
      await expect(service.saveGlobalRole(body)).resolves.toEqual(BUSY);
      db.executeRef.mockResolvedValue({ success: false, error: { code: '55P03', message: 'could not obtain lock on row in relation "GlobalRole"' } });
      await expect(service.saveGlobalRole(body)).resolves.toEqual(BUSY);
    });

    it('answers Failed (never the database text) on any other failure', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'insert or update on table "RoleDetail" violates check' });
      expectNoDbText(await service.saveGlobalRole(body));
    });
  });
});
