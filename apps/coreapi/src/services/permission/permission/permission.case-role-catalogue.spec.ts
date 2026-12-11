import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { PermissionService } from './permission.service';

/*
 * The case role routes (2026-12-10, case role flow): et_case_role_detail, et_case_role_coverage and et_case_role_save,
 * called through db.executeRef without their et_ prefix. No database: executeRef is mocked, as in
 * permission.role-catalogue.spec.ts.
 */

const ADMIN = '11111111-1111-4111-8111-111111111111';
const CASE = '33333333-3333-4333-8333-333333333333';
const ROLE = '44444444-4444-4444-8444-444444444444';
const COPY = '55555555-5555-4555-8555-555555555555';
const VERSION = '2.' + '0123456789abcdef'.repeat(2);
const NEXT = '3.' + 'fedcba9876543210'.repeat(2);
const FAILED = { msg: -1, value: 'Failed' };
const BUSY = { msg: -1, value: 'Roles are being updated, try again' };

describe('PermissionService case role catalogue', () => {
  const db = { executeRef: jest.fn(), rowQuery: jest.fn() };
  const service = new PermissionService(db as unknown as DbService, {} as RedisDbService);

  beforeEach(() => jest.resetAllMocks());

  const sent = () => db.executeRef.mock.calls[0][1];
  const expectNoDbText = (res: unknown) => {
    expect(res).toEqual(FAILED);
    expect(res).not.toHaveProperty('error');
  };

  describe('getCaseCatalogue (GET permission/caserole/catalogue, Roles and access card)', () => {
    const row = {
      cKey: 'case.view_case', cHeading: 'Case', cGroup: 'Case', cLabel: 'View case', bSensitive: false, nOrder: 1, nPMid: null,
      cShowHeading: 'Case', cShowGroup: 'Case', nShowOrder: 1, bShowGlobal: true, bShowCase: true, cCaseLabel: null,
    };

    it('reads the catalogue table in its order, with no parameter from the request', async () => {
      db.rowQuery.mockResolvedValue({ success: true, data: [row] });
      await expect(service.getCaseCatalogue({ nCaseid: CASE, nMasterid: ADMIN })).resolves.toEqual([row]);
      expect(db.rowQuery).toHaveBeenCalledTimes(1);
      const [sql, params] = db.rowQuery.mock.calls[0];
      expect(sql).toMatch(/FROM public\."PermissionCatalogue" c\s+ORDER BY c\."nOrder"$/);
      for (const col of Object.keys(row)) expect(sql).toContain(`c."${col}"`);
      expect(params ?? []).toEqual([]);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('answers Failed (never the database text) when the read fails or answers no list', async () => {
      db.rowQuery.mockResolvedValue({ success: false, error: 'relation "PermissionCatalogue" does not exist' });
      expectNoDbText(await service.getCaseCatalogue({ nCaseid: CASE, nMasterid: ADMIN }));
      db.rowQuery.mockResolvedValue({ success: true, data: null });
      expectNoDbText(await service.getCaseCatalogue({ nCaseid: CASE, nMasterid: ADMIN }));
      db.rowQuery.mockRejectedValue(new Error('connection lost'));
      expectNoDbText(await service.getCaseCatalogue({ nCaseid: CASE, nMasterid: ADMIN }));
    });
  });

  describe('getCaseRoleDetail (GET permission/caserole/detail)', () => {
    const row = {
      msg: 1, value: 'Detail', nCaseid: CASE, nRoleid: ROLE, cRole: 'Witness', bDefault: true, bCustom: false, nBaseRoleid: ROLE,
      cPurpose: null, cAppliesTo: 'party', nBasedOnRoleid: null, jOn: ['case.view_case'], jRoleOn: ['case.view_case', 'exp.marked_pdf'],
      cVersion: VERSION,
    };

    it('passes nCaseid, nRoleid and nMasterid only and returns the one row', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      await expect(service.getCaseRoleDetail({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN, extra: 'x' } as never)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef.mock.calls[0][0]).toBe('case_role_detail');
      expect(sent()).toStrictEqual({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN });
    });

    it('passes a refusal row on as it came', async () => {
      const refusal = { ...Object.fromEntries(Object.keys(row).map((k) => [k, null])), msg: -1, value: 'Role not found', nCaseid: CASE, nRoleid: ROLE };
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.getCaseRoleDetail({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual(refusal);
    });

    it('answers Failed (never the database text) when the call fails', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'relation "CaseRoleRevision" does not exist' });
      expectNoDbText(await service.getCaseRoleDetail({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN }));
    });

    it('answers the busy row when the call fails with 55P03', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: { code: '55P03', message: 'lock' } });
      await expect(service.getCaseRoleDetail({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual(BUSY);
    });
  });

  describe('getCaseRoleCoverage (GET permission/caseroles/coverage)', () => {
    const rows = [{ nRoleid: ROLE, cHeading: 'Case', nOn: 2 }, { nRoleid: COPY, cHeading: 'Export', nOn: 1 }];

    it('passes nCaseid and nMasterid only and returns the rows', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [rows] });
      await expect(service.getCaseRoleCoverage({ nCaseid: CASE, nMasterid: ADMIN, nRoleid: ROLE } as never)).resolves.toEqual(rows);
      expect(db.executeRef.mock.calls[0][0]).toBe('case_role_coverage');
      expect(sent()).toStrictEqual({ nCaseid: CASE, nMasterid: ADMIN });
    });

    it('a refusal row becomes { msg: -1, value }', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
      await expect(service.getCaseRoleCoverage({ nCaseid: CASE, nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Not allowed' });
    });

    it('an empty list stays an empty list', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[]] });
      await expect(service.getCaseRoleCoverage({ nCaseid: CASE, nMasterid: ADMIN })).resolves.toEqual([]);
    });

    it('answers Failed (never the database text) when the call fails', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'boom' });
      expectNoDbText(await service.getCaseRoleCoverage({ nCaseid: CASE, nMasterid: ADMIN }));
    });
  });

  describe('saveCaseRole (POST permission/caserole/save)', () => {
    const body = {
      nCaseid: CASE, nRoleid: ROLE, cRole: 'Paralegal', nBasedOnRoleid: null as string | null, jOn: ['case.view_case', 'exp.marked_pdf'],
      cPurpose: 'Prepares bundles', cAppliesTo: 'case' as const, cVersion: VERSION, nMasterid: ADMIN,
    };

    it('a full edit passes exactly the nine keys, and drops any other body key', async () => {
      const row = { msg: 1, value: 'Saved', nRoleid: ROLE, cVersion: NEXT };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      await expect(service.saveCaseRole({ ...body, extra: 'x' } as never)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef.mock.calls[0][0]).toBe('case_role_save');
      expect(sent()).toStrictEqual({
        nCaseid: CASE, nRoleid: ROLE, cRole: 'Paralegal', nBasedOnRoleid: null, jOn: ['case.view_case', 'exp.marked_pdf'],
        cPurpose: 'Prepares bundles', cAppliesTo: 'case', cVersion: VERSION, nMasterid: ADMIN,
      });
    });

    it('an edit with only nCaseid, nRoleid, jOn and cVersion sends no c key at all (QueryBuilder would turn a present one into "")', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Saved' }]] });
      await service.saveCaseRole({ nCaseid: CASE, nRoleid: ROLE, jOn: ['case.view_case'], cVersion: VERSION, nMasterid: ADMIN });
      expect(sent()).toStrictEqual({ nCaseid: CASE, nRoleid: ROLE, jOn: ['case.view_case'], cVersion: VERSION, nMasterid: ADMIN });
      for (const key of ['cRole', 'cPurpose', 'cAppliesTo', 'nBasedOnRoleid']) {
        expect(sent()).not.toHaveProperty(key);
      }
    });

    it('drops c keys that are null or empty, and nRoleid when null (a create)', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Saved' }]] });
      await service.saveCaseRole({ nCaseid: CASE, nRoleid: null, cRole: '', cPurpose: null, cAppliesTo: null, cVersion: '', jOn: [], nMasterid: ADMIN } as never);
      expect(sent()).toStrictEqual({ nCaseid: CASE, jOn: [], nMasterid: ADMIN });
    });

    it('a Blank create keeps nBasedOnRoleid null present and sends no nRoleid or cVersion', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Saved', nRoleid: ROLE, cVersion: '1.' + 'a'.repeat(32) }]] });
      await service.saveCaseRole({ nCaseid: CASE, cRole: 'Clerk', nBasedOnRoleid: null, jOn: [], cAppliesTo: 'teams', nMasterid: ADMIN });
      expect(sent()).toStrictEqual({ nCaseid: CASE, cRole: 'Clerk', nBasedOnRoleid: null, jOn: [], cAppliesTo: 'teams', nMasterid: ADMIN });
      expect(sent().nBasedOnRoleid).toBeNull();
      expect(sent()).not.toHaveProperty('nRoleid');
      expect(sent()).not.toHaveProperty('cVersion');
    });

    it('a create from a role sends nBasedOnRoleid', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Saved' }]] });
      await service.saveCaseRole({ nCaseid: CASE, cRole: 'Copy', nBasedOnRoleid: COPY, jOn: ['case.view_case'], cAppliesTo: 'case', nMasterid: ADMIN });
      expect(sent()).toStrictEqual({ nCaseid: CASE, cRole: 'Copy', nBasedOnRoleid: COPY, jOn: ['case.view_case'], cAppliesTo: 'case', nMasterid: ADMIN });
    });

    it('passes a refusal row on as it came (Changed since you opened it carries the current cVersion)', async () => {
      const refusal = { msg: -1, value: 'Changed since you opened it', nRoleid: ROLE, cVersion: NEXT };
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.saveCaseRole(body)).resolves.toEqual(refusal);
    });

    it('answers "Roles are being updated, try again" when the call fails with 55P03 (its message, and the error code)', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'Roles are being updated, try again' });
      await expect(service.saveCaseRole(body)).resolves.toEqual(BUSY);
      db.executeRef.mockResolvedValue({ success: false, error: { code: '55P03', message: 'could not obtain lock on row in relation "RoleMaster"' } });
      await expect(service.saveCaseRole(body)).resolves.toEqual(BUSY);
    });

    it('answers the busy row on a deadlock (40P01) and does not retry the write', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: { code: '40P01', message: 'deadlock detected' } });
      await expect(service.saveCaseRole(body)).resolves.toEqual(BUSY);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
    });

    it('answers Failed (never the database text) on any other failure', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'insert or update on table "CaseRoleCatalogueGrant" violates' });
      expectNoDbText(await service.saveCaseRole(body));
    });
  });

  // 2026-12-10b (addendum): "Reset to default" of one role in one case, all 185 permissions (et_case_role_reset).
  describe('resetCaseRole (POST permission/caserole/reset)', () => {
    const body = { nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN };

    it('passes exactly nCaseid, nRoleid and nMasterid, drops any other body key, and returns the one row', async () => {
      const row = { msg: 1, value: 'Reset', nRoleid: ROLE, cVersion: NEXT };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      await expect(service.resetCaseRole({ ...body, jOn: ['case.view_case'], cVersion: VERSION, nUserid: COPY } as never)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef.mock.calls[0][0]).toBe('case_role_reset');
      expect(sent()).toStrictEqual({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN });
    });

    it.each([
      ['Not allowed', { msg: -1, value: 'Not allowed', nRoleid: ROLE, cVersion: null }],
      ['Role not found', { msg: -1, value: 'Role not found', nRoleid: ROLE, cVersion: null }],
      ['Invalid request', { msg: -1, value: 'Invalid request', nRoleid: null, cVersion: null }],
      ['the busy answer of the function itself', { msg: -1, value: 'Roles are being updated, try again', nRoleid: ROLE, cVersion: null }],
    ])('passes a refusal row on as it came (%s)', async (_label, refusal) => {
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.resetCaseRole(body)).resolves.toEqual(refusal);
    });

    it('answers "Roles are being updated, try again" when the call fails with 55P03 (its message, and the error code)', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'Roles are being updated, try again' });
      await expect(service.resetCaseRole(body)).resolves.toEqual(BUSY);
      db.executeRef.mockResolvedValue({ success: false, error: { code: '55P03', message: 'could not obtain lock on row in relation "RolePermission"' } });
      await expect(service.resetCaseRole(body)).resolves.toEqual(BUSY);
    });

    it('answers the busy row on a deadlock (40P01) and does not retry the write', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: { code: '40P01', message: 'deadlock detected' } });
      await expect(service.resetCaseRole(body)).resolves.toEqual(BUSY);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
    });

    it('answers Failed (never the database text) on any other failure or an empty answer', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'relation "CaseRoleLog" does not exist' });
      expectNoDbText(await service.resetCaseRole(body));
      db.executeRef.mockResolvedValue({ success: true, data: [[]] });
      expectNoDbText(await service.resetCaseRole(body));
    });
  });
});
