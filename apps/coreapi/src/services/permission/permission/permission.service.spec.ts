import { DbService } from '@app/global/db/pg/db.service';
import { QueryBuilderService } from '@app/global/db/pg/query-builder.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { Logger } from '@nestjs/common';
import { PermissionService } from './permission.service';

/*
 * How DbService.executeRef passes a request to an et_* function (libs/global/src/db/pg/db.service.ts executeRef and
 * query-builder.service.ts buildQuery/setNullValues, read 2026-12-04 for the case roles routes):
 *   - `ref` is read (number of cursors, default 1) and deleted from the params object;
 *   - the rest is copied, each key cleaned by its first letter: `n` and `b` keys are kept exactly as sent (a JS
 *     boolean stays a JSON boolean, false included; a number stays a number); `c` keys become '' when empty or
 *     missing; `j` keys are sent as JSON text; any other key (e.g. `permission`) becomes '' when empty;
 *   - the object is JSON.stringify'd (keys whose value is undefined are dropped, so an absent optional uuid reaches
 *     the function as a missing key = NULL), single quotes are doubled, and it is sent as ONE json literal:
 *     select * from public.et_<name>('<json>','r1');fetch all in "r1";
 *   - success: { success: true, data: [rows of r1, ...] }; failure: { success: false, error }.
 * So et_pm_enforcement_set receives "bEnforce":true/false (it accepts a JSON boolean), et_case_rolebuilder receives
 * a missing cRole as "" (its 'D' branch ignores the name) and a missing nRoleid / nCopyRoleid as NULL.
 */

const CASE = '33333333-3333-4333-8333-333333333333';
const ADMIN = '11111111-1111-4111-8111-111111111111';
const ROLE = '44444444-4444-4444-8444-444444444444';
const COPY = '55555555-5555-4555-8555-555555555555';

describe('PermissionService', () => {
  const db = { executeRef: jest.fn() };
  const service = new PermissionService(db as unknown as DbService, {} as RedisDbService);

  beforeEach(() => jest.resetAllMocks());

  it('returns the case permissions from the database for the requested user and case', async () => {
    const query = { nCaseid: 'case-1', nMasterid: 'user-1' } as never;
    const permissions = { canRead: true, canWrite: false };
    db.executeRef.mockResolvedValue({ success: true, data: [[permissions]] });

    await expect(service.getUserCasepermission(query)).resolves.toEqual(permissions);
    expect(db.executeRef).toHaveBeenCalledWith('pm_get_case_permission', query);
  });

  it('returns a failure instead of permissions when the database lookup fails', async () => {
    db.executeRef.mockResolvedValue({ success: false, error: 'unavailable' });

    await expect(service.getUserCasepermission({} as never)).resolves.toEqual({
      msg: -1, value: 'Failed to fetch', error: 'unavailable',
    });
  });

  it('reports a failed permission reset rather than claiming success', async () => {
    const body = { nCaseid: 'case-1', nMasterid: 'admin-1' } as never;
    db.executeRef.mockResolvedValue({ success: false, error: 'write failed' });

    await expect(service.resetPermission(body)).resolves.toEqual({
      msg: -1, value: 'updation failed', error: 'write failed',
    });
    expect(db.executeRef).toHaveBeenCalledWith('pm_reset_permission', body);
  });

  describe('roleBuilder (POST permission/rolebuilder)', () => {
    it('calls et_case_rolebuilder with the request and returns its one row', async () => {
      const body = { nCaseid: CASE, permission: 'N', cRole: 'Junior Counsel', nCopyRoleid: COPY, nMasterid: ADMIN } as never;
      const row = { msg: 1, value: 'Created', nRoleid: ROLE, nUsers: 0 };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });

      await expect(service.roleBuilder(body)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('case_rolebuilder', body);
    });

    it('returns a refusal row as it came (msg -1, value, nUsers), e.g. a role of another case', async () => {
      const refusal = { msg: -1, value: 'Role not found', nRoleid: ROLE, nUsers: null };
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.roleBuilder({ nCaseid: CASE, permission: 'D', nRoleid: ROLE } as never)).resolves.toEqual(refusal);

      const hasUsers = { msg: -1, value: 'Role has users', nRoleid: ROLE, nUsers: 2 };
      db.executeRef.mockResolvedValue({ success: true, data: [[hasUsers]] });
      await expect(service.roleBuilder({ nCaseid: CASE, permission: 'D', nRoleid: ROLE } as never)).resolves.toEqual(hasUsers);
    });

    it('reports a database failure in the failure shape', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'down' });
      await expect(service.roleBuilder({ nCaseid: CASE, permission: 'N' } as never)).resolves.toEqual({ msg: -1, value: 'Failed', error: 'down' });
    });

    it('never answers nothing: a missing row is a failure, not an empty 201', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[]] });
      await expect(service.roleBuilder({ nCaseid: CASE, permission: 'N' } as never)).resolves.toEqual({ msg: -1, value: 'Failed' });
    });
  });

  describe('getEnforcement (GET permission/enforcement)', () => {
    it('calls et_pm_enforcement_list for the caller and returns all its rows', async () => {
      const rows = [
        { nPMid: 1, cModule: 'Realtime', cType: 'RT', bEnforce: false, nBlocked: 3 },
        { nPMid: 2, cModule: 'Workspace', cType: 'WS', bEnforce: true, nBlocked: 0 },
      ];
      db.executeRef.mockResolvedValue({ success: true, data: [rows] });

      await expect(service.getEnforcement({ nMasterid: ADMIN })).resolves.toEqual(rows);
      expect(db.executeRef).toHaveBeenCalledWith('pm_enforcement_list', { nMasterid: ADMIN });
    });

    it('passes the function refusal through as a one-row list (the front end reads msg -1 as an error)', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
      await expect(service.getEnforcement({ nMasterid: ADMIN })).resolves.toEqual([{ msg: -1, value: 'Not allowed' }]);
    });

    it('reports a database failure in the failure shape', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'down' });
      await expect(service.getEnforcement({ nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Failed', error: 'down' });
    });
  });

  describe('setEnforcement (POST permission/enforcement)', () => {
    it('forwards nPMid, the boolean bEnforce and the nMasterid it received, unchanged', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Updated' }]] });

      await expect(service.setEnforcement({ nPMid: 3, bEnforce: false, nMasterid: ADMIN })).resolves.toEqual({ msg: 1, value: 'Updated' });
      expect(db.executeRef).toHaveBeenCalledWith('pm_enforcement_set', { nPMid: 3, bEnforce: false, nMasterid: ADMIN });
      const sent = db.executeRef.mock.calls[0][1];
      expect(sent.bEnforce).toBe(false);
      expect(sent.nMasterid).toBe(ADMIN);
    });

    it('returns a refusal row as it came', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
      await expect(service.setEnforcement({ nPMid: 3, bEnforce: true, nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Not allowed' });
    });

    it('reports a database failure in the failure shape', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'down' });
      await expect(service.setEnforcement({ nPMid: 3, bEnforce: true, nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Failed', error: 'down' });
    });

    it('never answers nothing: a missing row is a failure', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[]] });
      await expect(service.setEnforcement({ nPMid: 3, bEnforce: true, nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Failed' });
    });
  });

  describe('getRoleModules (GET permission/rolemodules)', () => {
    it('returns the module list of a role', async () => {
      const rows = [{ nPMid: 1, cModule: 'Realtime', bValue: true }, { nPMid: 2, cModule: 'Workspace', bValue: false }];
      db.executeRef.mockResolvedValue({ success: true, data: [rows] });
      await expect(service.getRoleModules({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual(rows);
      expect(db.executeRef).toHaveBeenCalledWith('pm_role_modules', { nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN });
    });

    it('maps the function refusal (a role not valid in the case) to the failure shape, not a module list', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Role not found' }]] });
      await expect(service.getRoleModules({ nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual({
        msg: -1, value: 'Failed to fetch', error: 'Role not found',
      });
    });

    it('still reports a database failure as before', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'down' });
      await expect(service.getRoleModules({ nCaseid: CASE, nRoleid: ROLE })).resolves.toEqual({ msg: -1, value: 'Failed to fetch', error: 'down' });
    });
  });

  describe('getUserpermissionList (GET permission/permissionlist)', () => {
    it('returns the row untouched, jEnforced included (super admin row: jPermission null)', async () => {
      const row = { msg: 1, jPermission: null, jEnforced: ['RT', 'WS'] };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      const res = await service.getUserpermissionList({ nCaseid: CASE, nMasterid: ADMIN });
      expect(res).toBe(row);
      expect(res).toEqual({ msg: 1, jPermission: null, jEnforced: ['RT', 'WS'] });
    });
  });

  /*
   * Global roles (2026-12-04, owner decision D5). Each method sends only the keys its et_global_* function reads (a
   * key the DTO does not know never reaches the SQL, even if a caller skips the pipe), returns the function's row (a
   * refusal row { msg -1, value } as it came), and answers a database failure with { msg -1, value 'Failed' } and no
   * database text.
   */
  const FAILED = { msg: -1, value: 'Failed' };
  const expectNoDbText = (res: unknown) => {
    expect(res).toEqual(FAILED);
    expect(res).not.toHaveProperty('error');
  };

  describe('getGlobalRoles (GET permission/globalroles)', () => {
    const rows = [
      { nRoleid: ROLE, cRole: 'Case Admin', bDefault: true, bCustom: false, nBaseRoleid: null, nSrno: 1, jDenied: [5, 15], nCasesDiffer: 0, nHolders: 1, nHoldersDisabled: 0 },
      { nRoleid: COPY, cRole: 'Paralegal', bDefault: false, bCustom: true, nBaseRoleid: ROLE, nSrno: null, jDenied: [], nCasesDiffer: 2, nHolders: 0, nHoldersDisabled: 1 },
    ];

    it('calls et_global_rolelist with the caller only and returns every row', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [rows] });
      await expect(service.getGlobalRoles({ nMasterid: ADMIN, nCaseid: CASE } as never)).resolves.toEqual(rows);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('global_rolelist', { nMasterid: ADMIN });
      expect(db.executeRef.mock.calls[0][1]).not.toHaveProperty('nCaseid');
    });

    it('turns the function refusal into the refusal object, not a one-row list', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
      await expect(service.getGlobalRoles({ nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Not allowed' });
    });

    it('answers an empty list as an empty list', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[]] });
      await expect(service.getGlobalRoles({ nMasterid: ADMIN })).resolves.toEqual([]);
    });

    it('reports a database failure without the database text', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'relation "GlobalRole" does not exist' });
      expectNoDbText(await service.getGlobalRoles({ nMasterid: ADMIN }));
    });
  });

  describe('globalRoleBuilder (POST permission/globalrole)', () => {
    it('sends exactly permission, cRole, nRoleid, nCopyRoleid, jDenied and nMasterid; returns the row', async () => {
      const row = { msg: 1, value: 'Created', nRoleid: ROLE, nUsers: 0 };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      const body = { permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY, jDenied: [5, 15], nMasterid: ADMIN, nCaseid: CASE } as never;
      await expect(service.globalRoleBuilder(body)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledWith('global_rolebuilder',
        { permission: 'N', cRole: 'Paralegal', nRoleid: undefined, nCopyRoleid: COPY, jDenied: [5, 15], nMasterid: ADMIN });
      expect(Object.keys(db.executeRef.mock.calls[0][1]).sort()).toEqual(['cRole', 'jDenied', 'nCopyRoleid', 'nMasterid', 'nRoleid', 'permission']);
    });

    it('returns a refusal row as it came (e.g. Role has users with nUsers)', async () => {
      const refusal = { msg: -1, value: 'Role has users', nRoleid: ROLE, nUsers: 3 };
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.globalRoleBuilder({ permission: 'D', nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual(refusal);
    });

    it('reports a database failure without the database text, and a missing row as a failure', async () => {
      db.executeRef.mockResolvedValue({ success: false, error: 'deadlock detected' });
      expectNoDbText(await service.globalRoleBuilder({ permission: 'D', nRoleid: ROLE, nMasterid: ADMIN }));
      db.executeRef.mockResolvedValue({ success: true, data: [[]] });
      expectNoDbText(await service.globalRoleBuilder({ permission: 'D', nRoleid: ROLE, nMasterid: ADMIN }));
    });
  });

  describe('setGlobalRoleTemplate (POST permission/globalrole/template)', () => {
    it('sends exactly nRoleid, jDenied (an empty list kept) and nMasterid; returns the row', async () => {
      const row = { msg: 1, value: 'Updated', nRoleid: ROLE, jDenied: [], nCasesDiffer: 4 };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      await expect(service.setGlobalRoleTemplate({ nRoleid: ROLE, jDenied: [], nMasterid: ADMIN, extra: 1 } as never)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledWith('global_role_template', { nRoleid: ROLE, jDenied: [], nMasterid: ADMIN });
      expect(Object.keys(db.executeRef.mock.calls[0][1]).sort()).toEqual(['jDenied', 'nMasterid', 'nRoleid']);
    });

    it('returns a refusal row as it came; a database failure without the database text', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Unknown permission', jDenied: null, nCasesDiffer: null }]] });
      await expect(service.setGlobalRoleTemplate({ nRoleid: ROLE, jDenied: [3], nMasterid: ADMIN }))
        .resolves.toEqual({ msg: -1, value: 'Unknown permission', jDenied: null, nCasesDiffer: null });
      db.executeRef.mockResolvedValue({ success: false, error: 'canceling statement due to lock timeout' });
      expectNoDbText(await service.setGlobalRoleTemplate({ nRoleid: ROLE, jDenied: [3], nMasterid: ADMIN }));
    });
  });

  describe('previewGlobalRoleApply / applyGlobalRole (GET apply-preview, POST apply)', () => {
    it('preview: calls et_global_role_apply_preview with nRoleid and nMasterid only; returns the counts row', async () => {
      const row = { msg: 1, value: 'Preview', nRoleid: ROLE, nCases: 3, nPeople: 7, nPeopleDisabled: 1 };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      await expect(service.previewGlobalRoleApply({ nRoleid: ROLE, nMasterid: ADMIN, nCaseid: CASE } as never)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledWith('global_role_apply_preview', { nRoleid: ROLE, nMasterid: ADMIN });
      expect(Object.keys(db.executeRef.mock.calls[0][1]).sort()).toEqual(['nMasterid', 'nRoleid']);
    });

    it('apply: calls et_global_role_apply with nRoleid and nMasterid only; returns the counts row', async () => {
      const row = { msg: 1, value: 'Applied', nRoleid: ROLE, nCases: 3, nPeople: 7, nPeopleDisabled: 1 };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      await expect(service.applyGlobalRole({ nRoleid: ROLE, nMasterid: ADMIN, nCaseid: CASE } as never)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('global_role_apply', { nRoleid: ROLE, nMasterid: ADMIN });
      expect(Object.keys(db.executeRef.mock.calls[0][1]).sort()).toEqual(['nMasterid', 'nRoleid']);
    });

    it('both return a refusal row as it came and a database failure without the database text', async () => {
      const refusal = { msg: -1, value: 'Role not found', nRoleid: null, nCases: null, nPeople: null, nPeopleDisabled: null };
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.previewGlobalRoleApply({ nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual(refusal);
      await expect(service.applyGlobalRole({ nRoleid: ROLE, nMasterid: ADMIN })).resolves.toEqual(refusal);
      db.executeRef.mockResolvedValue({ success: false, error: 'connection terminated' });
      expectNoDbText(await service.previewGlobalRoleApply({ nRoleid: ROLE, nMasterid: ADMIN }));
      expectNoDbText(await service.applyGlobalRole({ nRoleid: ROLE, nMasterid: ADMIN }));
      db.executeRef.mockResolvedValue({ success: true, data: [] });
      expectNoDbText(await service.applyGlobalRole({ nRoleid: ROLE, nMasterid: ADMIN }));
    });
  });

  describe('getGlobalUserRoles (GET permission/userroles)', () => {
    const page = {
      msg: 1, value: 'Users', nTotal: 1, nPageNumber: 1, nPageSize: 50,
      jRows: [{ nUserid: ADMIN, cFname: 'Ada', cLname: 'Admin', cEmail: 'ada@example.test', bSuperAdmin: false, cUserStatus: 'enabled',
        nCaseid: CASE, cCasename: 'Alpha v Beta', cCaseno: 'C1', nTeamid: null, cTeamname: null, nRoleid: ROLE, cRole: 'Case Admin', cRoleKind: 'default' }],
    };

    it('sends exactly the filters, the page and nMasterid; returns the one envelope row', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[page]] });
      const query = { cSearch: 'ada', nRoleid: ROLE, nCaseid: CASE, pageNumber: 2, pageSize: 20, nMasterid: ADMIN, nUserid: COPY } as never;
      await expect(service.getGlobalUserRoles(query)).resolves.toEqual(page);
      expect(db.executeRef).toHaveBeenCalledWith('global_userroles',
        { cSearch: 'ada', nRoleid: ROLE, nCaseid: CASE, pageNumber: 2, pageSize: 20, nMasterid: ADMIN });
      expect(Object.keys(db.executeRef.mock.calls[0][1]).sort())
        .toEqual(['cSearch', 'nCaseid', 'nMasterid', 'nRoleid', 'pageNumber', 'pageSize']);
    });

    it('returns the refusal row as it came; a database failure without the database text', async () => {
      db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Not allowed' }]] });
      await expect(service.getGlobalUserRoles({ nMasterid: ADMIN })).resolves.toEqual({ msg: -1, value: 'Not allowed' });
      db.executeRef.mockResolvedValue({ success: false, error: 'syntax error at or near "x"' });
      expectNoDbText(await service.getGlobalUserRoles({ nMasterid: ADMIN }));
    });
  });

  describe('setGlobalUserRole (POST permission/userrole)', () => {
    const body = { nUserid: COPY, nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN };

    it('sends exactly nUserid, nCaseid, nRoleid and nMasterid to et_global_userrole_set; returns the one row', async () => {
      const row = { msg: 1, value: 'Updated', nUserid: COPY, nCaseid: CASE, nRoleid: ROLE, nPreviousRoleid: null };
      db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
      // Extra keys never reach the function (the route refuses them anyway): no team, no profile field.
      await expect(service.setGlobalUserRole({ ...body, nTeamid: CASE, cFname: 'Eve' } as never)).resolves.toEqual(row);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('global_userrole_set', body);
      expect(Object.keys(db.executeRef.mock.calls[0][1]).sort()).toEqual(['nCaseid', 'nMasterid', 'nRoleid', 'nUserid']);
    });

    it('returns a refusal row as it came; a database failure without the database text; a missing row as a failure', async () => {
      const refusal = { msg: -1, value: 'Same role', nUserid: COPY, nCaseid: CASE, nRoleid: ROLE, nPreviousRoleid: ROLE };
      db.executeRef.mockResolvedValue({ success: true, data: [[refusal]] });
      await expect(service.setGlobalUserRole(body)).resolves.toEqual(refusal);
      db.executeRef.mockResolvedValue({ success: false, error: 'deadlock detected on relation "TeamRelation"' });
      expectNoDbText(await service.setGlobalUserRole(body));
      db.executeRef.mockResolvedValue({ success: true, data: [[]] });
      await expect(service.setGlobalUserRole(body)).resolves.toEqual({ msg: -1, value: 'Failed' });
    });
  });
});

describe('executeRef request text for the new functions (real QueryBuilderService)', () => {
  const builder = new QueryBuilderService();
  beforeAll(() => jest.spyOn(Logger.prototype, 'log').mockImplementation(() => undefined));
  afterAll(() => jest.restoreAllMocks());
  const jsonOf = (sql: string) => JSON.parse(sql.slice(sql.indexOf("('") + 2, sql.indexOf("',")).replace(/''/g, "'"));

  it('sends bEnforce false as a JSON boolean false and nPMid as a number', () => {
    const sql = builder.buildQuery({ nPMid: 3, bEnforce: false, nMasterid: ADMIN }, 'pm_enforcement_set', 1);
    expect(sql.startsWith('select * from public.et_pm_enforcement_set (')).toBe(true);
    expect(jsonOf(sql)).toEqual({ nPMid: 3, bEnforce: false, nMasterid: ADMIN });
  });

  it('sends a rolebuilder remove with an empty cRole and no nCopyRoleid', () => {
    const sql = builder.buildQuery({ nCaseid: CASE, permission: 'D', nRoleid: ROLE, cRole: undefined, nCopyRoleid: undefined, nMasterid: ADMIN }, 'case_rolebuilder', 1);
    expect(sql.startsWith('select * from public.et_case_rolebuilder (')).toBe(true);
    expect(jsonOf(sql)).toEqual({ nCaseid: CASE, permission: 'D', nRoleid: ROLE, cRole: '', nMasterid: ADMIN });
  });

  it("doubles a quote in a role name so it stays inside the one json literal", () => {
    const sql = builder.buildQuery({ nCaseid: CASE, permission: 'N', cRole: "Counsel's clerk", nCopyRoleid: COPY }, 'case_rolebuilder', 1);
    expect(sql).toContain(`"cRole":"Counsel''s clerk"`);
    expect(jsonOf(sql).cRole).toBe("Counsel's clerk");
  });

  // Global roles: et_global_denied_arg accepts jDenied as a JSON array or as a string holding one (task 14a), and
  // treats a missing / null jDenied on create as "the copy source's template".
  it('sends a global role jDenied as JSON text, [] kept as "[]", a missing one as null', () => {
    const create = builder.buildQuery({ permission: 'N', cRole: 'Paralegal', nRoleid: undefined, nCopyRoleid: COPY, jDenied: [5, 15], nMasterid: ADMIN }, 'global_rolebuilder', 1);
    expect(create.startsWith('select * from public.et_global_rolebuilder (')).toBe(true);
    expect(jsonOf(create)).toEqual({ permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY, jDenied: '[5,15]', nMasterid: ADMIN });
    const copyTemplate = builder.buildQuery({ permission: 'N', cRole: 'Paralegal', nCopyRoleid: COPY, jDenied: undefined, nMasterid: ADMIN }, 'global_rolebuilder', 1);
    expect(jsonOf(copyTemplate).jDenied).toBeNull();
    const empty = builder.buildQuery({ nRoleid: ROLE, jDenied: [], nMasterid: ADMIN }, 'global_role_template', 1);
    expect(jsonOf(empty)).toEqual({ nRoleid: ROLE, jDenied: '[]', nMasterid: ADMIN });
  });

  it('sends the users-with-roles filters: missing ones as "" or absent (= no filter / the default), numbers as numbers', () => {
    const none = builder.buildQuery({ cSearch: undefined, nRoleid: undefined, nCaseid: undefined, pageNumber: undefined, pageSize: undefined, nMasterid: ADMIN }, 'global_userroles', 1);
    expect(none.startsWith('select * from public.et_global_userroles (')).toBe(true);
    expect(jsonOf(none)).toEqual({ cSearch: '', pageNumber: '', pageSize: '', nMasterid: ADMIN });
    const all = builder.buildQuery({ cSearch: "O'Brien", nRoleid: ROLE, nCaseid: CASE, pageNumber: 2, pageSize: 100, nMasterid: ADMIN }, 'global_userroles', 1);
    expect(all).toContain(`"cSearch":"O''Brien"`);
    expect(jsonOf(all)).toEqual({ cSearch: "O'Brien", nRoleid: ROLE, nCaseid: CASE, pageNumber: 2, pageSize: 100, nMasterid: ADMIN });
  });

  it('sends the role change ids as they are (n keys are kept as sent)', () => {
    const sql = builder.buildQuery({ nUserid: COPY, nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN }, 'global_userrole_set', 1);
    expect(sql.startsWith('select * from public.et_global_userrole_set (')).toBe(true);
    expect(jsonOf(sql)).toEqual({ nUserid: COPY, nCaseid: CASE, nRoleid: ROLE, nMasterid: ADMIN });
  });
});
