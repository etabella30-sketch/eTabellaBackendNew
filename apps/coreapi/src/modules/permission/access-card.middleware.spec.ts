import {
  ACCESS, ACCESS_DENIED, CASE_ADMIN_ROLE_REFUSAL, CASE_ADMIN_ROLE_SQL, GLOBAL_ROLE_KEYS_SQL, KEYS_GAINED_SQL, MODULE_KEYS_SQL,
  NOT_HELD_MESSAGE, PERSON_DENIED_KEYS_SQL, PERSON_LOCKED, PERSON_TARGET_SQL, AccessPersonMiddleware, AccessPersonResetMiddleware,
  AccessReadMiddleware, AccessRoleBuilderMiddleware, AccessRoleResetMiddleware, AccessRoleSaveMiddleware, AccessTeamMiddleware,
} from './access-card.middleware';

/**
 * Roles and access card (plan 2026-12-11-roles-and-access-card, owner R1-R4): the permission routes check the function's
 * key for a case admin, never let a case admin give or change the Case Admin role (R2), let them give only keys they hold
 * themselves (R2 (b)), and change the permissions of anyone in the case but super admins, case admins and themselves (R4).
 */
const CASE = '33333333-3333-4333-8333-333333333333';
const OTHER_CASE = '44444444-4444-4444-8444-444444444444';
const ME = '11111111-1111-4111-8111-111111111111';
const CA_ROLE = '8632ee5c-e854-411c-b83d-c21656ad39ac';
const CA_COPY = 'c0c0c0c0-c0c0-4c0c-8c0c-c0c0c0c0c0c0';
const ROLE = 'd1d1d1d1-d1d1-4d1d-8d1d-d1d1d1d1d1d1';
const P1 = 'c1c1c1c1-c1c1-4c1c-8c1c-c1c1c1c1c1c1';
const PEER = 'c2c2c2c2-c2c2-4c2c-8c2c-c2c2c2c2c2c2';
const BOSS = 'c3c3c3c3-c3c3-4c3c-8c3c-c3c3c3c3c3c3';
const STRANGER = 'c4c4c4c4-c4c4-4c4c-8c4c-c4c4c4c4c4c4';
const TEAM_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const TEAM_X = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const VIEW = 'case.view_case';
const K1 = 'reader.k1';
const K2 = 'reader.k2';

interface World {
  adminOf: string[]; keys: string[]; caRoles: string[]; roleOn: Record<string, string[]>; globalOn: Record<string, string[]>;
  moduleKeys: Record<string, string[]>; denied: Record<string, string[]>; teamCase: Record<string, string>; down?: boolean;
  targets: Record<string, { isAdmin: boolean; nHere: number; nAdmin: number }>;
}
let world: World;
const ok = (data: unknown[]) => ({ success: true, data });
const db = {
  rowQuery: jest.fn(async (sql: string, params: any[] = []): Promise<any> => {
    if (/et_my_case_allows/.test(sql)) return ok([{ ok: world.keys.includes(String(params[2])) }]);
    if (/"nRoleid" = \$3 and "cStatus"/.test(sql)) return ok(world.adminOf.includes(String(params[0])) ? [{ '?column?': 1 }] : []);
    if (world.down) return { success: false, error: 'down' };
    if (sql === CASE_ADMIN_ROLE_SQL) return ok([{ bCaseAdmin: world.caRoles.includes(String(params[0]).toLowerCase()) }]);
    if (sql === KEYS_GAINED_SQL) {
      const on = params[2] ? world.roleOn[String(params[2])] ?? [] : [];
      return ok([{ aKeys: (params[3] as string[]).filter((k) => !on.includes(k) && !world.keys.includes(k)) }]);
    }
    if (sql === GLOBAL_ROLE_KEYS_SQL) return ok([{ aKeys: world.globalOn[String(params[0])] ?? [] }]);
    if (sql === MODULE_KEYS_SQL) return ok([{ aKeys: world.moduleKeys[String(params[0])] ?? [] }]);
    if (sql === PERSON_DENIED_KEYS_SQL) return ok([{ aKeys: world.denied[String(params[1])] ?? [] }]);
    if (sql === PERSON_TARGET_SQL) {
      const t = world.targets[String(params[0])];
      return ok(t ? [t] : []);
    }
    if (/FROM "TeamMaster" WHERE "nTeamid"/.test(sql)) {
      const c = world.teamCase[String(params[0])];
      return ok(c ? [{ nCaseid: c }] : []);
    }
    throw new Error(`unexpected SQL: ${sql}`);
  }),
};

function run(mw: { use: (req: any, res: any, next: any) => unknown }, req: any) {
  const res: any = { statusCode: 200, body: undefined as unknown };
  res.status = jest.fn((s: number) => { res.statusCode = s; return res; });
  res.json = jest.fn((b: unknown) => { res.body = b; return res; });
  const next = jest.fn();
  return Promise.resolve(mw.use(req, res, next)).then(() => ({ res, next }));
}
const ALL = [VIEW, ...Object.values(ACCESS)];
const setWorld = (more: Partial<World> = {}) => {
  world = {
    adminOf: [CASE], keys: ALL, caRoles: [CA_ROLE, CA_COPY], roleOn: { [ROLE]: [K1] }, globalOn: {}, moduleKeys: {}, denied: {},
    teamCase: { [TEAM_A]: CASE, [TEAM_X]: OTHER_CASE },
    targets: {
      [P1]: { isAdmin: false, nHere: 1, nAdmin: 0 }, [PEER]: { isAdmin: false, nHere: 1, nAdmin: 1 },
      [BOSS]: { isAdmin: true, nHere: 1, nAdmin: 0 }, [STRANGER]: { isAdmin: false, nHere: 0, nAdmin: 0 },
      [ME]: { isAdmin: false, nHere: 1, nAdmin: 1 },
    },
    ...more,
  };
};
const post = (body: object, more: Partial<World> = {}) => {
  setWorld(more);
  return { isAdmin: false, method: 'POST', body: { nCaseid: CASE, nMasterid: ME, ...body }, query: {} };
};
const get = (query: object, more: Partial<World> = {}) => {
  setWorld(more);
  return { isAdmin: false, method: 'GET', body: {}, query: { nCaseid: CASE, nMasterid: ME, ...query } };
};
const refusedWith = (key: string) => ({ message: ACCESS_DENIED[key], cCode: 'permission_denied', cKey: key });
const notHeld = (keys: string[]) => ({ message: NOT_HELD_MESSAGE, cCode: 'permission_not_held', jKeys: keys });
const locked = (lock: keyof typeof PERSON_LOCKED) => ({ message: PERSON_LOCKED[lock], cCode: 'person_locked', cLock: lock });
const without = (...keys: string[]) => ALL.filter((k) => !keys.includes(k));

beforeEach(() => jest.clearAllMocks());

describe('AccessReadMiddleware - the role and permission reads', () => {
  const mw = () => new AccessReadMiddleware(db as any);
  it('lets a super admin through without a check', async () => {
    const req = { ...get({}), isAdmin: true };
    expect((await run(mw(), req)).next).toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
  });
  it('needs View case', async () => {
    expect((await run(mw(), get({}, { keys: [] }))).res.body).toEqual(refusedWith(VIEW));
    expect((await run(mw(), get({}, { keys: [VIEW] }))).next).toHaveBeenCalled();
  });
  it('refuses someone who is not a Case Admin of the case as before', async () => {
    expect((await run(mw(), get({}, { adminOf: [] }))).res.body).toEqual({ message: 'Case Admin rights required' });
  });
});

describe('AccessRoleBuilderMiddleware - rolebuilder (create, rename, remove a role of the case)', () => {
  const mw = () => new AccessRoleBuilderMiddleware(db as any);
  it.each([
    ['N', ACCESS.CREATE_ROLE, { cRole: 'Junior' }],
    ['E', ACCESS.RENAME_ROLE, { nRoleid: ROLE, cRole: 'Senior' }],
    ['D', ACCESS.REMOVE_ROLE, { nRoleid: ROLE }],
  ])('%s needs %s', async (permission, key, more) => {
    expect((await run(mw(), post({ permission, ...more }, { keys: without(key) }))).res.body).toEqual(refusedWith(key));
    expect((await run(mw(), post({ permission, ...more }))).next).toHaveBeenCalled();
  });
  it.each([
    ['rename', { permission: 'E', nRoleid: CA_ROLE, cRole: 'Boss' }],
    ['remove', { permission: 'D', nRoleid: CA_COPY }],
    ['copy', { permission: 'N', cRole: 'Mini admin', nCopyRoleid: CA_ROLE.toUpperCase() }],
  ])('never lets a case admin %s the Case Admin role or a role based on it', async (_what, body) => {
    const { res, next } = await run(mw(), post(body));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(CASE_ADMIN_ROLE_REFUSAL);
    expect(next).not.toHaveBeenCalled();
  });
});

describe('AccessRoleSaveMiddleware - caserole/save (create or edit a role in the case)', () => {
  const mw = () => new AccessRoleSaveMiddleware(db as any);
  it('needs Create or copy role for a new role, Edit role permissions for an existing one', async () => {
    const add = { nRoleid: null, cRole: 'Junior', jOn: [] };
    expect((await run(mw(), post(add, { keys: without(ACCESS.CREATE_ROLE) }))).res.body).toEqual(refusedWith(ACCESS.CREATE_ROLE));
    expect((await run(mw(), post(add))).next).toHaveBeenCalled();
    const edit = { nRoleid: ROLE, jOn: [K1], cVersion: 'v1' };
    expect((await run(mw(), post(edit, { keys: without(ACCESS.EDIT_ROLE) }))).res.body).toEqual(refusedWith(ACCESS.EDIT_ROLE));
    expect((await run(mw(), post(edit))).next).toHaveBeenCalled();
  });
  it('never saves the Case Admin role, a role based on it, or a new role based on it, even with every key', async () => {
    for (const body of [{ nRoleid: CA_ROLE, jOn: [] }, { nRoleid: CA_COPY, jOn: [] }, { nRoleid: null, cRole: 'X', nBasedOnRoleid: CA_ROLE, jOn: [] }]) {
      const { res, next } = await run(mw(), post(body));
      expect(res.body).toEqual(CASE_ADMIN_ROLE_REFUSAL);
      expect(next).not.toHaveBeenCalled();
    }
  });
  it('lets a case admin turn on only keys they hold; a key the role already has stays', async () => {
    const keys = [...ALL, K1];
    expect((await run(mw(), post({ nRoleid: ROLE, jOn: [K1, K2] }, { keys }))).res.body).toEqual(notHeld([K2]));
    expect((await run(mw(), post({ nRoleid: ROLE, jOn: [K1] }, { keys: ALL }))).next).toHaveBeenCalled();
    expect((await run(mw(), post({ nRoleid: ROLE, jOn: [K1, K2] }, { keys: [...ALL, K2] }))).next).toHaveBeenCalled();
  });
  it('compares a new role with the role it is based on, and a new role from nothing with no key', async () => {
    expect((await run(mw(), post({ nRoleid: null, cRole: 'Copy', nBasedOnRoleid: ROLE, jOn: [K1] }))).next).toHaveBeenCalled();
    expect((await run(mw(), post({ nRoleid: null, cRole: 'New', jOn: [K1] }))).res.body).toEqual(notHeld([K1]));
  });
  it('refuses when the check cannot be read', async () => {
    const { res } = await run(mw(), post({ nRoleid: ROLE, jOn: [K1] }, { down: true }));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual({ message: 'Your permissions could not be checked. Try again.', cCode: 'permission_denied' });
  });
});

describe('AccessRoleResetMiddleware - caserole/reset (follow the global role again)', () => {
  const mw = () => new AccessRoleResetMiddleware(db as any);
  it('needs Reset role to default and never resets the Case Admin role', async () => {
    expect((await run(mw(), post({ nRoleid: ROLE }, { keys: without(ACCESS.RESET_ROLE) }))).res.body).toEqual(refusedWith(ACCESS.RESET_ROLE));
    expect((await run(mw(), post({ nRoleid: CA_ROLE }))).res.body).toEqual(CASE_ADMIN_ROLE_REFUSAL);
    expect((await run(mw(), post({ nRoleid: ROLE }))).next).toHaveBeenCalled();
  });
  it('refuses a reset that would turn on a key the case admin does not hold', async () => {
    expect((await run(mw(), post({ nRoleid: ROLE }, { globalOn: { [ROLE]: [K1, K2] } }))).res.body).toEqual(notHeld([K2]));
  });
});

describe('AccessPersonMiddleware - usercatalogueoverride and useroverride (a person in this case)', () => {
  const mw = () => new AccessPersonMiddleware(db as any);
  it("needs Change a person's permissions", async () => {
    const body = { nUserid: P1, cKey: ACCESS.RENAME_ROLE, cState: 'deny' };
    expect((await run(mw(), post(body, { keys: without(ACCESS.PERSON_PERMS) }))).res.body).toEqual(refusedWith(ACCESS.PERSON_PERMS));
    expect((await run(mw(), post(body))).next).toHaveBeenCalled();
  });
  it.each([
    [ME, 'self'], [PEER, 'case_admin'], [BOSS, 'super_admin'], [STRANGER, 'not_member'],
    ['99999999-9999-4999-8999-999999999999', 'unknown'],
  ] as const)('locks %s (%s)', async (nUserid, lock) => {
    const { res, next } = await run(mw(), post({ nUserid, cKey: K1, cState: 'deny' }));
    expect(res.body).toEqual(locked(lock));
    expect(next).not.toHaveBeenCalled();
  });
  it('lets a case admin allow (or give back to the role) only a key they hold', async () => {
    expect((await run(mw(), post({ nUserid: P1, cKey: K2, cState: 'allow' }))).res.body).toEqual(notHeld([K2]));
    expect((await run(mw(), post({ nUserid: P1, cKey: K2, cState: 'role' }))).res.body).toEqual(notHeld([K2]));
    expect((await run(mw(), post({ nUserid: P1, cKey: K2, cState: 'deny' }))).next).toHaveBeenCalled();
    expect((await run(mw(), post({ nUserid: P1, cKey: K2, cState: 'allow' }, { keys: [...ALL, K2] }))).next).toHaveBeenCalled();
  });
  it('checks every key of a legacy module (useroverride nPMid)', async () => {
    const more = { moduleKeys: { '4': [K1, K2] }, keys: [...ALL, K1] };
    expect((await run(mw(), post({ nUserid: P1, nPMid: 4, cState: 'allow' }, more))).res.body).toEqual(notHeld([K2]));
  });
});

describe('AccessPersonResetMiddleware - resetpermission', () => {
  const mw = () => new AccessPersonResetMiddleware(db as any);
  it('leaves the role branch to a super admin', async () => {
    const { res } = await run(mw(), post({ nRoleid: ROLE }));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual({ message: 'Only a super admin can reset a role this way.', cCode: 'permission_denied' });
  });
  it('needs Reset a person to role, the person rule, and every key the reset gives back held', async () => {
    expect((await run(mw(), post({ nUserid: P1 }, { keys: without(ACCESS.RESET_PERSON) }))).res.body).toEqual(refusedWith(ACCESS.RESET_PERSON));
    expect((await run(mw(), post({ nUserid: PEER }))).res.body).toEqual(locked('case_admin'));
    expect((await run(mw(), post({ nUserid: P1 }, { denied: { [P1]: [K2] } }))).res.body).toEqual(notHeld([K2]));
    expect((await run(mw(), post({ nUserid: P1 }))).next).toHaveBeenCalled();
  });
});

describe('AccessTeamMiddleware - teamcatalogueoverride and teamoverride', () => {
  const mw = () => new AccessTeamMiddleware(db as any);
  it("needs Change a team's permissions, a team of this case, and only keys the case admin holds", async () => {
    const body = { nTeamid: TEAM_A, cKey: K1, cState: 'deny' };
    expect((await run(mw(), post(body, { keys: without(ACCESS.TEAM_PERMS) }))).res.body).toEqual(refusedWith(ACCESS.TEAM_PERMS));
    expect((await run(mw(), post({ ...body, nTeamid: TEAM_X }))).res.statusCode).toBe(403);
    expect((await run(mw(), post({ ...body, cState: 'allow' }))).res.body).toEqual(notHeld([K1]));
    expect((await run(mw(), post(body))).next).toHaveBeenCalled();
  });
});

describe('PERSON_DENIED_KEYS_SQL (what Reset to role can give back)', () => {
  // e2e 2026-12-11 on the isolated stack: reading every "UserPermission" row asked a case admin to hold keys Reset never
  // gives back (the role's own denials, Live feed among them): Reset was refused for almost everyone. A Reset clears the
  // person's own changes and rebuilds their rows from the team verdict, else the role (et_perm_recompute without the
  // person's change): it gives back exactly the modules denied now that are not denied after it, a direct denial with
  // no change row included, and the keys of the person's own Deny changes.
  it("reads the person's own Deny changes and the modules denied now but not after a Reset", () => {
    expect(PERSON_DENIED_KEYS_SQL).toMatch(/"UserCatalogueOverride" o WHERE o\."nCaseid" = \$1::uuid AND o\."nUserid" = \$2::uuid AND o\."bActive" AND NOT o\."bAllow"/);
    expect(PERSON_DENIED_KEYS_SQL).toMatch(/FROM "UserPermission" up WHERE up\."nCaseid" = \$1::uuid AND up\."nUserid" = \$2::uuid AND NOT coalesce\(/);
    expect(PERSON_DENIED_KEYS_SQL).toMatch(/\(SELECT NOT v\."bAllow" FROM public\.et_team_perm_verdict\(\$1::uuid, \$2::uuid\) v WHERE v\."nPMid" = up\."nPMid"\)/);
    expect(PERSON_DENIED_KEYS_SQL).toMatch(/EXISTS \(SELECT 1 FROM public\.et_user_role_denied\(\$1::uuid, \$2::uuid\) d WHERE d\."nPMid" = up\."nPMid"\)\)/);
  });
});
