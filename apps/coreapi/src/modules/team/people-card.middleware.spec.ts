import {
  CHANGE_USER_ROLE, PEOPLE, PEOPLE_DENIED, PeopleAssignMiddleware, PeopleImportMiddleware, PeopleAccessLimitMiddleware,
  PeopleFindMiddleware, PeopleReadMiddleware, PeopleTeamDeleteMiddleware, PeopleTeamMiddleware, membershipChanges, membershipKeys,
} from './people-card.middleware';

/**
 * People and teams card (plan 2026-12-11, tasks S1, S2, S4): the team routes check the function's key for a case admin
 * (View case first), a super admin is not checked, and a refusal is a flat 403 { message, cCode, cKey } before any
 * procedure runs. The fake database answers only the checks: the Case Admin row, et_my_case_allows, the team's case and
 * the case's membership.
 */
const CASE = '33333333-3333-4333-8333-333333333333';
const OTHER_CASE = '44444444-4444-4444-8444-444444444444';
const ME = '11111111-1111-4111-8111-111111111111';
const TEAM_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const TEAM_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const P1 = 'c1c1c1c1-c1c1-4c1c-8c1c-c1c1c1c1c1c1';
const P2 = 'c2c2c2c2-c2c2-4c2c-8c2c-c2c2c2c2c2c2';
const P3 = 'c3c3c3c3-c3c3-4c3c-8c3c-c3c3c3c3c3c3';
const VIEW = 'case.view_case';

interface World { adminOf: string[]; keys: string[]; teamCase: Record<string, string>; members: Array<{ nUserid: string; nTeamid: string }> | null }
let world: World;
const db = {
  rowQuery: jest.fn(async (sql: string, params: unknown[] = []): Promise<any> => {
    if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: world.keys.includes(String(params[2])) }] };
    if (/"nRoleid" = \$3/.test(sql)) return { success: true, data: world.adminOf.includes(String(params[0])) ? [{ '?column?': 1 }] : [] };
    if (/FROM "TeamMaster" WHERE "nTeamid"/.test(sql)) {
      const c = world.teamCase[String(params[0])];
      return { success: true, data: c ? [{ nCaseid: c }] : [] };
    }
    if (/FROM "TeamRelation" WHERE "nCaseid" = \$1$/.test(sql.trim())) {
      return world.members ? { success: true, data: world.members } : { success: false, error: 'down' };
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
const caseAdmin = (body: object, more: Partial<World> = {}) => {
  world = { adminOf: [CASE], keys: [VIEW], teamCase: { [TEAM_A]: CASE, [TEAM_B]: CASE }, members: [], ...more };
  return { isAdmin: false, method: 'POST', body: { nCaseid: CASE, nMasterid: ME, ...body }, query: {} };
};
const refusedWith = (key: string) => ({ message: PEOPLE_DENIED[key], cCode: 'permission_denied', cKey: key });

beforeEach(() => jest.clearAllMocks());

describe('membershipChanges (S2)', () => {
  const pair = (u: string, t: string) => ({ u, t });
  const before = [{ nUserid: P1, nTeamid: TEAM_A }, { nUserid: P2, nTeamid: TEAM_A }];

  it('sees nothing when the list is sent back as it is', () => {
    expect(membershipChanges(before, [pair(P1, TEAM_A), pair(P2, TEAM_A)])).toEqual({ added: [], removed: [], moved: [] });
  });
  it('sees a person new to the case as added', () => {
    expect(membershipChanges(before, [pair(P1, TEAM_A), pair(P2, TEAM_A), pair(P3, TEAM_B)]).added).toEqual([P3]);
  });
  it('sees a person left out of the list as removed', () => {
    expect(membershipChanges(before, [pair(P1, TEAM_A)]).removed).toEqual([P2]);
  });
  it('sees a person on another team as moved', () => {
    expect(membershipChanges(before, [pair(P1, TEAM_B), pair(P2, TEAM_A)]).moved).toEqual([P1]);
  });
  it('compares ids without regard to letter case', () => {
    expect(membershipChanges(before, [pair(P1.toUpperCase(), TEAM_A.toUpperCase()), pair(P2, TEAM_A)])).toEqual({ added: [], removed: [], moved: [] });
  });
  it('counts a person sent twice once', () => {
    expect(membershipChanges([], [pair(P3, TEAM_A), pair(P3, TEAM_A)]).added).toEqual([P3]);
  });
  it('asks one key per kind of change', () => {
    expect(membershipKeys({ added: [P3], removed: [P2], moved: [P1] })).toEqual([PEOPLE.ADD_EXISTING, PEOPLE.REMOVE_USER, PEOPLE.MOVE_USER]);
    expect(membershipKeys({ added: [], removed: [], moved: [] })).toEqual([]);
  });
});

describe('PeopleTeamMiddleware - teambuilder (S1)', () => {
  const mw = () => new PeopleTeamMiddleware(db as any);

  it('lets a super admin through without a check', async () => {
    const { next } = await run(mw(), { isAdmin: true, body: { nCaseid: CASE, permission: 'N' } });
    expect(next).toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
  });
  it('needs Create team for a new team', async () => {
    const off = await run(mw(), caseAdmin({ permission: 'N', cTeamname: 'X' }));
    expect(off.res.statusCode).toBe(403);
    expect(off.res.body).toEqual(refusedWith(PEOPLE.CREATE_TEAM));
    expect(off.next).not.toHaveBeenCalled();
    const on = await run(mw(), caseAdmin({ permission: 'N' }, { keys: [VIEW, PEOPLE.CREATE_TEAM] }));
    expect(on.next).toHaveBeenCalled();
  });
  it('needs Edit team to change a team', async () => {
    const off = await run(mw(), caseAdmin({ permission: 'E', nTeamid: TEAM_A }, { keys: [VIEW, PEOPLE.CREATE_TEAM] }));
    expect(off.res.body).toEqual(refusedWith(PEOPLE.EDIT_TEAM));
    const on = await run(mw(), caseAdmin({ permission: 'E', nTeamid: TEAM_A }, { keys: [VIEW, PEOPLE.EDIT_TEAM] }));
    expect(on.next).toHaveBeenCalled();
  });
  it('needs View case before anything else', async () => {
    const { res } = await run(mw(), caseAdmin({ permission: 'N' }, { keys: [PEOPLE.CREATE_TEAM] }));
    expect(res.body).toEqual(refusedWith(VIEW));
  });
  it('refuses someone who is not a Case Admin of the case as before', async () => {
    const { res, next } = await run(mw(), caseAdmin({ permission: 'N' }, { adminOf: [OTHER_CASE], keys: [VIEW, PEOPLE.CREATE_TEAM] }));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual({ message: 'Case Admin rights required' });
    expect(next).not.toHaveBeenCalled();
  });
  it('leaves any other permission value to the service, which refuses it', async () => {
    const { next } = await run(mw(), caseAdmin({ permission: 'D' }));
    expect(next).toHaveBeenCalled();
  });
});

describe('PeopleTeamDeleteMiddleware - teamdelete (S1)', () => {
  const mw = () => new PeopleTeamDeleteMiddleware(db as any);

  it('needs Delete team in the case the team belongs to', async () => {
    const off = await run(mw(), caseAdmin({ nTeamid: TEAM_A }));
    expect(off.res.body).toEqual(refusedWith(PEOPLE.DELETE_TEAM));
    const on = await run(mw(), caseAdmin({ nTeamid: TEAM_A }, { keys: [VIEW, PEOPLE.DELETE_TEAM] }));
    expect(on.next).toHaveBeenCalled();
  });
  it('refuses a team of another case, whatever case the request names', async () => {
    const { res, next } = await run(mw(), caseAdmin({ nTeamid: TEAM_B }, {
      keys: [VIEW, PEOPLE.DELETE_TEAM], teamCase: { [TEAM_A]: CASE, [TEAM_B]: OTHER_CASE },
    }));
    expect(res.statusCode).toBe(403);
    expect(next).not.toHaveBeenCalled();
  });
  it('leaves an unknown team to the service, which refuses it before the procedure', async () => {
    const { next } = await run(mw(), caseAdmin({ nTeamid: P3 }, { keys: [VIEW, PEOPLE.DELETE_TEAM] }));
    expect(next).toHaveBeenCalled();
  });
});

describe('PeopleReadMiddleware - teamlist, accesslimits, members/export (S1)', () => {
  const mw = () => new PeopleReadMiddleware(db as any);
  const get = (more: Partial<World>) => {
    const req = caseAdmin({}, more);
    return { ...req, method: 'GET', body: {}, query: { nCaseid: CASE, nMasterid: ME } };
  };

  it('needs View case', async () => {
    expect((await run(mw(), get({ keys: [] }))).res.body).toEqual(refusedWith(VIEW));
    expect((await run(mw(), get({ keys: [VIEW] }))).next).toHaveBeenCalled();
  });
});

describe('PeopleFindMiddleware - members/find (Add existing user by email, 2026-12-11)', () => {
  const mw = () => new PeopleFindMiddleware(db as any);
  const get = (more: Partial<World>) => {
    const req = caseAdmin({}, more);
    return { ...req, method: 'GET', body: {}, query: { nCaseid: CASE, cEmail: 'p2@example.test', nMasterid: ME } };
  };

  it('needs View case, then Add existing user to case', async () => {
    expect((await run(mw(), get({ keys: [] }))).res.body).toEqual(refusedWith(VIEW));
    expect((await run(mw(), get({ keys: [VIEW] }))).res.body).toEqual(refusedWith(PEOPLE.ADD_EXISTING));
    expect((await run(mw(), get({ keys: [VIEW, PEOPLE.ADD_EXISTING] }))).next).toHaveBeenCalled();
  });
});

describe('PeopleAccessLimitMiddleware - accesslimit (S3)', () => {
  const mw = () => new PeopleAccessLimitMiddleware(db as any);

  it('needs Set access end date', async () => {
    const body = { nUserid: P1, dAccessEnd: '2027-01-14' };
    expect((await run(mw(), caseAdmin(body))).res.body).toEqual(refusedWith(PEOPLE.SET_ACCESS_END));
    expect((await run(mw(), caseAdmin(body, { keys: [VIEW, PEOPLE.SET_ACCESS_END] }))).next).toHaveBeenCalled();
  });
});

describe('PeopleAssignMiddleware - assignteam (S2)', () => {
  const mw = () => new PeopleAssignMiddleware(db as any);
  const members = [{ nUserid: P1, nTeamid: TEAM_A }, { nUserid: P2, nTeamid: TEAM_A }];
  const send = (jUsers: object[], keys: string[], more: Partial<World> = {}) => caseAdmin({ jUsers }, { members, keys: [VIEW, ...keys], ...more });

  it('lets an unchanged list through with View case', async () => {
    expect((await run(mw(), send([{ u: P1, t: TEAM_A }, { u: P2, t: TEAM_A }], []))).next).toHaveBeenCalled();
  });
  it('needs Add existing user to case for someone new', async () => {
    const jUsers = [{ u: P1, t: TEAM_A }, { u: P2, t: TEAM_A }, { u: P3, t: TEAM_B }];
    expect((await run(mw(), send(jUsers, []))).res.body).toEqual(refusedWith(PEOPLE.ADD_EXISTING));
    expect((await run(mw(), send(jUsers, [PEOPLE.ADD_EXISTING]))).next).toHaveBeenCalled();
  });
  it('needs Remove user from case for someone left out (the list is a full replacement)', async () => {
    const jUsers = [{ u: P1, t: TEAM_A }];
    expect((await run(mw(), send(jUsers, [PEOPLE.MOVE_USER, PEOPLE.ADD_EXISTING]))).res.body).toEqual(refusedWith(PEOPLE.REMOVE_USER));
    expect((await run(mw(), send(jUsers, [PEOPLE.REMOVE_USER]))).next).toHaveBeenCalled();
  });
  it('needs Move user between teams for a team change', async () => {
    const jUsers = [{ u: P1, t: TEAM_B }, { u: P2, t: TEAM_A }];
    expect((await run(mw(), send(jUsers, []))).res.body).toEqual(refusedWith(PEOPLE.MOVE_USER));
    expect((await run(mw(), send(jUsers, [PEOPLE.MOVE_USER]))).next).toHaveBeenCalled();
  });
  it('needs every key when one request makes several kinds of change', async () => {
    const jUsers = [{ u: P1, t: TEAM_B }, { u: P3, t: TEAM_A }];
    const some = await run(mw(), send(jUsers, [PEOPLE.MOVE_USER, PEOPLE.ADD_EXISTING]));
    expect(some.res.body).toEqual(refusedWith(PEOPLE.REMOVE_USER));
    const all = await run(mw(), send(jUsers, [PEOPLE.MOVE_USER, PEOPLE.ADD_EXISTING, PEOPLE.REMOVE_USER]));
    expect(all.next).toHaveBeenCalled();
  });
  it('refuses when the membership cannot be read', async () => {
    const { res, next } = await run(mw(), send([{ u: P1, t: TEAM_A }], [PEOPLE.REMOVE_USER], { members: null }));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(expect.objectContaining({ cCode: 'permission_denied' }));
    expect(next).not.toHaveBeenCalled();
  });
  it('leaves a malformed list to the service, which refuses it', async () => {
    expect((await run(mw(), caseAdmin({ jUsers: 'nope' }, { members }))).next).toHaveBeenCalled();
  });
  it('lets a super admin through without reading anything', async () => {
    const { next } = await run(mw(), { isAdmin: true, body: { nCaseid: CASE, jUsers: [] } });
    expect(next).toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
  });
});

describe('PeopleImportMiddleware - members/bulk-add (S4)', () => {
  const mw = () => new PeopleImportMiddleware(db as any);
  const row = (more: object = {}) => ({ n: 2, e: 'p2@example.test', t: 'Claimant', ...more });

  it('needs Add existing user to case, on a dry run too', async () => {
    const body = { bDryRun: true, jRows: [row()] };
    expect((await run(mw(), caseAdmin(body))).res.body).toEqual(refusedWith(PEOPLE.ADD_EXISTING));
    expect((await run(mw(), caseAdmin(body, { keys: [VIEW, PEOPLE.ADD_EXISTING] }))).next).toHaveBeenCalled();
  });
  it('also needs Set access end date when a row carries an access end, and refuses the whole file without it', async () => {
    const body = { bDryRun: false, jRows: [row(), row({ n: 3, e: 'p3@example.test', d: '2027-01-14' })] };
    expect((await run(mw(), caseAdmin(body, { keys: [VIEW, PEOPLE.ADD_EXISTING] }))).res.body).toEqual(refusedWith(PEOPLE.SET_ACCESS_END));
    expect((await run(mw(), caseAdmin(body, { keys: [VIEW, PEOPLE.ADD_EXISTING, PEOPLE.SET_ACCESS_END] }))).next).toHaveBeenCalled();
  });
  it('does not fail on rows that are not a list (the validation pipe answers those)', async () => {
    const { res } = await run(mw(), caseAdmin({ jRows: 'nope' }));
    expect(res.body).toEqual(refusedWith(PEOPLE.ADD_EXISTING));
  });
});

describe('refusal copy', () => {
  it('has a sentence for every key the card checks', () => {
    for (const key of [...Object.values(PEOPLE), CHANGE_USER_ROLE, VIEW]) expect(PEOPLE_DENIED[key]).toMatch(/^You do not have permission to /);
  });
});
