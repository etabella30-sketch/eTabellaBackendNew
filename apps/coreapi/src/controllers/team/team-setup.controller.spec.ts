import { INestApplication, Module, ValidationPipe } from '@nestjs/common';
import { ConfigModule, ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import { getRedisConnectionToken } from '@nestjs-modules/ioredis';
import * as cookieParser from 'cookie-parser';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { TeamSetupModule } from '../../modules/team/team-setup.module';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { CASE_ADMIN_ROLE_SQL, KEYS_GAINED_SQL, ROLE_KEYS_SQL } from '../../modules/permission/role-grant-guard';

const SECRET = 'team-module-test-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const TARGET = '22222222-2222-4222-8222-222222222222';
const FORGED = '33333333-3333-4333-8333-333333333333';
const CASE = '44444444-4444-4444-8444-444444444444';

@Module({ imports: [ConfigModule.forRoot({ isGlobal: true, ignoreEnvFile: true }), TeamSetupModule] })
class TeamHarness {}

describe('production TeamSetupModule access control', () => {
  let app: INestApplication;
  let admin = false;
  // People and teams card (2026-12-11): the Case Admin row, the key checks and the membership read answer by their SQL,
  // so the answers a test queues on serviceRows stay in step with the service's own reads. A case admin
  // (caseAdminNow) has every key on.
  let caseAdminNow = false;
  const serviceRows = jest.fn(async (..._args: unknown[]) => ({ success: true, data: [] } as any));
  const rowAnswer = async (sql: string, params?: unknown[]) => {
    if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: caseAdminNow }] };
    if (/"nCaseid" = \$1 and "nUserid" = \$2 and "nRoleid" = \$3/.test(sql)) return { success: true, data: caseAdminNow ? [{ '?column?': 1 }] : [] };
    if (/^SELECT "nUserid", "nTeamid" FROM "TeamRelation" WHERE "nCaseid" = \$1$/.test(sql)) return { success: true, data: [] };
    // Roles and access card (2026-12-11): only the Case Admin role is the Case Admin role, and a role adds no key the case
    // admin lacks (people-card.middleware.spec.ts covers the refusals).
    if (sql === CASE_ADMIN_ROLE_SQL) return { success: true, data: [{ bCaseAdmin: String(params?.[0]).toLowerCase() === '8632ee5c-e854-411c-b83d-c21656ad39ac' }] };
    if (sql === ROLE_KEYS_SQL || sql === KEYS_GAINED_SQL) return { success: true, data: [{ aKeys: [] }] };
    return serviceRows(sql, params);
  };
  const db = {
    rowQuery: jest.fn(rowAnswer),
    executeRef: jest.fn(async () => ({ success: true, data: [[{ msg: 1 }]] })),
  };
  const redis = {
    getValue: jest.fn(withActiveAccountCache(async () => JSON.stringify({ id: 'browser-1', a: admin }))),
    deleteValue: jest.fn(async () => undefined),
  };

  beforeAll(async () => {
    const testing = await Test.createTestingModule({ imports: [TeamHarness] })
      .overrideProvider(DbService).useValue(db)
      .overrideProvider(RedisDbService).useValue(redis)
      .overrideProvider(ConfigService).useValue({ get: (key: string) => key === 'JWT_SECRET' ? SECRET : undefined })
      .overrideProvider(getRedisConnectionToken()).useValue({})
      .overrideProvider('KAFKA_SERVICE').useValue({ connect: jest.fn(), close: jest.fn(), emit: jest.fn(), send: jest.fn() })
      .compile();
    app = testing.createNestApplication({ logger: false });
    app.use(cookieParser());
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    await app.init();
  });

  afterAll(async () => { await app?.close(); });
  beforeEach(() => { admin = false; caseAdminNow = false; jest.clearAllMocks(); });
  const token = () => jwt.sign({ userId: USER, broweserId: 'browser-1' }, SECRET);

  it('rejects an unsigned user deletion before reaching the database', async () => {
    const res = await request(app.getHttpServer()).post('/team-setup/userdelete')
      .send({ nUserid: TARGET, permission: 'D' });
    expect(res.status).toBe(403);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('rejects a non-admin user deletion even with a forged actor', async () => {
    const res = await request(app.getHttpServer()).post('/team-setup/userdelete')
      .set('Cookie', `access_token=${token()}`).send({ nUserid: TARGET, nMasterid: FORGED, permission: 'D' });
    expect(res.status).toBe(403);
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(redis.deleteValue).not.toHaveBeenCalled();
  });

  it('allows a global admin to delete a user and invalidate that user session', async () => {
    admin = true;
    const res = await request(app.getHttpServer()).post('/team-setup/userdelete')
      .set('Cookie', `access_token=${token()}`).send({ nUserid: TARGET, nMasterid: FORGED, permission: 'D' });
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ msg: 1 });
    expect(db.executeRef).toHaveBeenCalledWith('userbuilder', expect.objectContaining({ nUserid: TARGET, nMasterid: USER, permission: 'D' }));
    expect(redis.deleteValue).toHaveBeenCalledWith(`user/${TARGET}`);
  });

  // Migration E review E1: the team step (et_user_team_management) can deadlock with a role change from the global page
  // on the same person and case (40P01). The answer is the normal "try again", without the database text; no retry.
  it('userbuilder answers a deadlock in the team step with "try again" and no database text', async () => {
    admin = true;
    const TEAM = '66666666-6666-4666-8666-666666666666';
    const edit = { nUserid: TARGET, cFname: 'Mia', cLname: 'Member', cEmail: 'mia@example.test', nTZid: 1, nCaseid: CASE, nTeamid: TEAM, permission: 'E' };
    db.executeRef.mockImplementation((async (sp: string) => (sp === 'user_team_management'
      ? { success: false, error: { code: '40P01', message: 'deadlock detected', detail: 'relation "UserPermission"' } }
      : { success: true, data: [[{ msg: 1, value: 'Saved', nUserid: TARGET }]] })) as never);
    try {
      const res = await request(app.getHttpServer()).post('/team-setup/userbuilder')
        .set('Cookie', `access_token=${token()}`).send({ ...edit, nMasterid: FORGED });
      expect(res.status).toBe(201);
      expect(res.body).toEqual({ msg: -1, value: 'Roles are being updated, try again' });
      expect(res.text).not.toContain('UserPermission');
      expect(res.text).not.toContain('deadlock');
      expect(db.executeRef.mock.calls.map((c: unknown[]) => c[0])).toEqual(['userbuilder', 'user_team_management']);
      expect((db.executeRef.mock.calls as unknown[][])[1][1]).toEqual(expect.objectContaining({ nUserid: TARGET, nTeamid: TEAM, nMasterid: USER }));
    } finally {
      db.executeRef.mockImplementation((async () => ({ success: true, data: [[{ msg: 1 }]] })) as never);
    }
  });

  it('denies team assignment to a non-admin before any write', async () => {
    const res = await request(app.getHttpServer()).post('/team-setup/assignteam')
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, nMasterid: FORGED });
    expect(res.status).toBe(403);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.any(String), expect.arrayContaining([CASE, USER]));
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  // Case roles (2026-12-04): a jUsers item may name the member's role in the case (r).
  describe('assignteam role per member', () => {
    const MEMBER = '55555555-5555-4555-8555-555555555555', TEAM = '66666666-6666-4666-8666-666666666666', ROLE = '77777777-7777-4777-8777-777777777777';
    const post = (jUsers: unknown[]) => request(app.getHttpServer()).post('/team-setup/assignteam')
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, jUsers, nMasterid: FORGED });
    const asCaseAdmin = () => { caseAdminNow = true; };

    it('passes items with and without r to et_admin_case_teamsetup, for the signed-in actor', async () => {
      asCaseAdmin();
      serviceRows.mockResolvedValueOnce({ success: true, data: [] } as never); // no other Case Admin (Task 27 I2)
      serviceRows.mockResolvedValueOnce({ success: true, data: [{ nTeamid: TEAM }] } as never); // TEAM is a team of CASE (fix 3, C1)
      const res = await post([{ u: MEMBER, t: TEAM, r: ROLE }, { u: TARGET, t: TEAM }]);
      expect(res.status).toBe(201);
      expect(db.executeRef).toHaveBeenCalledWith('admin_case_teamsetup',
        { nCaseid: CASE, jUsers: [{ u: MEMBER, t: TEAM, r: ROLE }, { u: TARGET, t: TEAM }], nMasterid: USER });
    });

    // Task 27 I2: the controller hands the request to the service, so a Case Admin (not a super admin) who leaves
    // another Case Admin out of jUsers is refused before et_admin_case_teamsetup runs; a super admin is not.
    it('refuses a case admin who removes another case admin, before any write (Task 27 I2)', async () => {
      asCaseAdmin();
      serviceRows.mockResolvedValueOnce({ success: true, data: [{ nUserid: TARGET }] } as never);
      const res = await post([{ u: MEMBER, t: TEAM }]);
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ msg: -1, value: 'A case admin cannot change or remove another case admin' });
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('lets a super admin remove a case admin (Task 27 I2)', async () => {
      admin = true;
      serviceRows.mockResolvedValueOnce({ success: true, data: [{ nTeamid: TEAM }] } as never); // TEAM is a team of CASE (fix 3, C1)
      try {
        const res = await post([{ u: MEMBER, t: TEAM }]);
        expect(res.status).toBe(201);
        expect(db.executeRef).toHaveBeenCalledWith('admin_case_teamsetup', expect.objectContaining({ nCaseid: CASE }));
      } finally {
        serviceRows.mockResolvedValue({ success: true, data: [] } as never);
      }
    });

    it('refuses an item whose r is not a UUID with a 400, before the database', async () => {
      asCaseAdmin();
      const res = await post([{ u: MEMBER, t: TEAM, r: 'case-admin' }]);
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });
  });

  // Task 27 fix 3 (C1): teambuilder is case-admin gated on body.nCaseid, but et_teambuilder 'E' / 'D' act on the team
  // id alone. 'D' is refused by the request DTO; 'E' needs a team of body.nCaseid.
  describe('teambuilder stays in the request case (Task 27 fix 3, C1)', () => {
    const TEAM_X = '66666666-6666-4666-8666-666666666666';
    const post = (body: object) => request(app.getHttpServer()).post('/team-setup/teambuilder')
      .set('Cookie', `access_token=${token()}`).send({ nCaseid: CASE, cTeamname: 'A', cClr: 'red', nMasterid: FORGED, ...body });
    const asCaseAdmin = () => { caseAdminNow = true; };

    it("refuses 'D' from a case admin with a 400, before any SP", async () => {
      asCaseAdmin();
      const res = await post({ nTeamid: TEAM_X, permission: 'D' });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it("refuses 'E' on a team of another case with a 403, before any SP", async () => {
      asCaseAdmin();
      serviceRows.mockResolvedValueOnce({ success: true, data: [{ nCaseid: '99999999-9999-4999-8999-999999999999' }] } as never);
      const res = await post({ nTeamid: TEAM_X, permission: 'E' });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ msg: -1, value: 'Team not found' });
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it("runs 'E' on a team of the request case, for the signed-in actor", async () => {
      asCaseAdmin();
      serviceRows.mockResolvedValueOnce({ success: true, data: [{ nCaseid: CASE }] } as never);
      const res = await post({ nTeamid: TEAM_X, permission: 'E' });
      expect(res.status).toBe(201);
      expect(db.executeRef).toHaveBeenCalledWith('teambuilder', expect.objectContaining({ nCaseid: CASE, nTeamid: TEAM_X, permission: 'E', nMasterid: USER }));
    });

    // Team default role (2026-12-08): the role new members of the team get. A role id sets it, null clears it, and a
    // request without the key leaves it as it is (et_teambuilder reads whether the key is present).
    describe('default role of the team', () => {
      const ROLE = '77777777-7777-4777-8777-777777777777';
      const edit = async (extra: object) => {
        asCaseAdmin();
        serviceRows.mockResolvedValueOnce({ success: true, data: [{ nCaseid: CASE }] } as never);
        return post({ nTeamid: TEAM_X, permission: 'E', ...extra });
      };
      const sent = () => (db.executeRef.mock.calls[0] as unknown[])[1] as Record<string, unknown>;

      it('passes a role id on', async () => {
        expect((await edit({ nDefaultRoleid: ROLE })).status).toBe(201);
        expect(sent().nDefaultRoleid).toBe(ROLE);
      });

      it('passes null on as null (clear the default role)', async () => {
        expect((await edit({ nDefaultRoleid: null })).status).toBe(201);
        expect(sent()).toHaveProperty('nDefaultRoleid', null);
      });

      it('sends no key when the request has none (leave it unchanged)', async () => {
        expect((await edit({})).status).toBe(201);
        expect(JSON.parse(JSON.stringify(sent()))).not.toHaveProperty('nDefaultRoleid');
      });

      it.each([['text that is not a UUID', "x'; select 1"], ['an empty text', ''], ['a number', 7], ['a list', [ROLE]]])(
        'refuses %s with a 400, before the database', async (_label, value) => {
          const res = await edit({ nDefaultRoleid: value });
          expect(res.status).toBe(400);
          expect(db.executeRef).not.toHaveBeenCalled();
        });
    });
  });

  // Case roles (2026-12-04): rolelist names the case to add its custom roles; the caller comes from the token.
  describe('rolelist', () => {
    it('passes nCaseid and the signed-in user, never a forged one, with no case-admin check', async () => {
      const res = await request(app.getHttpServer()).get('/team-data/rolelist')
        .query({ nCaseid: CASE, nMasterid: FORGED }).set('Cookie', `access_token=${token()}`);
      expect(res.status).toBe(200);
      expect(db.rowQuery).not.toHaveBeenCalled();
      expect(db.executeRef).toHaveBeenCalledWith('rolelist', { nCaseid: CASE, nMasterid: USER });
    });

    it('still answers the legacy call without a query', async () => {
      const res = await request(app.getHttpServer()).get('/team-data/rolelist').set('Cookie', `access_token=${token()}`);
      expect(res.status).toBe(200);
      expect(db.executeRef).toHaveBeenCalledWith('rolelist', { nMasterid: USER });
    });

    it('refuses a case id that is not a UUID', async () => {
      const res = await request(app.getHttpServer()).get('/team-data/rolelist')
        .query({ nCaseid: 'case-1' }).set('Cookie', `access_token=${token()}`);
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses an unsigned call', async () => {
      expect((await request(app.getHttpServer()).get('/team-data/rolelist')).status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });
  });

  // Highlight colour preferences (owner 2026-11-23): a user reads and saves only their own row for a case.
  describe('highlight preferences', () => {
    const A = '55555555-5555-4555-8555-555555555555', B = '66666666-6666-4666-8666-666666666666', C = '77777777-7777-4777-8777-777777777777';
    const valid = () => ({ nCaseid: CASE, bOn: true, cMode: 'M', jMyOrder: [B, A], jCombos: { [`team:${A}+${B}`]: B }, nRev: 3 });
    const get = (query: Record<string, string>) => request(app.getHttpServer()).get('/team-setup/highlight-prefs').set('Cookie', `access_token=${token()}`).query(query);
    const post = (body: unknown) => request(app.getHttpServer()).post('/team-setup/highlight-prefs').set('Cookie', `access_token=${token()}`).send(body as object);

    it('refuses an unsigned read and an unsigned save before reaching the database', async () => {
      expect((await request(app.getHttpServer()).get('/team-setup/highlight-prefs').query({ nCaseid: CASE })).status).toBe(403);
      expect((await request(app.getHttpServer()).post('/team-setup/highlight-prefs').send(valid())).status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('reads for the signed-in user, never for a forged one', async () => {
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, bExists: false, bOn: true, cMode: 'D', jMyOrder: null, jCombos: {}, nRev: 0 }]] } as never);
      const res = await get({ nCaseid: CASE, nMasterid: FORGED });
      expect(res.status).toBe(200);
      expect(res.body).toEqual({ msg: 1, bExists: false, bOn: true, cMode: 'D', jMyOrder: null, jCombos: {}, nRev: 0 });
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('user_case_highlight_get', expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
    });

    it('a read needs a case id that is a UUID', async () => {
      expect((await get({})).status).toBe(400);
      expect((await get({ nCaseid: 'c1' })).status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('saves for the signed-in user, never for a forged one, and passes the preferences as sent', async () => {
      const res = await post({ ...valid(), nMasterid: FORGED });
      expect(res.status).toBe(201);
      expect(db.executeRef).toHaveBeenCalledTimes(1);
      expect(db.executeRef).toHaveBeenCalledWith('user_case_highlight_set', { ...valid(), nMasterid: USER });
    });

    it('accepts "never set" for My ranking and no saved choices', async () => {
      expect((await post({ nCaseid: CASE, bOn: false, cMode: 'D', jMyOrder: null, jCombos: {}, nRev: 0 })).status).toBe(201);
      expect((await post({ nCaseid: CASE, bOn: false, cMode: 'D', jCombos: {}, nRev: 0 })).status).toBe(201);
      expect((await post({ ...valid(), jCombos: { [`private:${A.toUpperCase()}+${B}+${C}`]: C } })).status).toBe(201);
    });

    it.each([
      ['no case', { nCaseid: undefined }],
      ['a case id that is not a UUID', { nCaseid: 'c1' }],
      ['a switch that is not true or false', { bOn: 'yes' }],
      ['an unknown mode', { cMode: 'X' }],
      ['a ranking that is not a list', { jMyOrder: 'a,b' }],
      ['a ranked id that is not a UUID', { jMyOrder: [A, "x'; DROP TABLE"] }],
      ['the same id ranked twice', { jMyOrder: [A, A.toUpperCase()] }],
      ['more than 200 ranked ids', { jMyOrder: Array.from({ length: 201 }, (_, n) => `40000000-0000-4000-8000-${n.toString(16).padStart(12, '0')}`) }],
      ['choices that are a list', { jCombos: [] }],
      ['no choices object', { jCombos: undefined }],
      ['a combination of one id', { jCombos: { [`team:${A}`]: A } }],
      ['a combination of an unknown kind', { jCombos: { [`other:${A}+${B}`]: A } }],
      ['a choice outside its combination', { jCombos: { [`team:${A}+${B}`]: C } }],
      ['a choice that is not text', { jCombos: { [`team:${A}+${B}`]: 5 } }],
      ['more than 500 choices', { jCombos: Object.fromEntries(Array.from({ length: 501 }, (_, n) => [`team:${A}+40000000-0000-4000-8000-${n.toString(16).padStart(12, '0')}`, A])) }],
      ['a negative revision', { nRev: -1 }],
      ['a revision that is not a whole number', { nRev: 1.5 }],
      ['no revision', { nRev: undefined }],
      ['a field the route does not know', { cName: 'x' }],
    ])('refuses %s before reaching the database', async (_label, change) => {
      const res = await post({ ...valid(), ...change });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('a save changed in another window comes back as msg -2 with the stored row', async () => {
      const stored = { msg: -2, value: 'These preferences were changed in another window', bExists: true, bOn: true, cMode: 'D', jMyOrder: null, jCombos: {}, nRev: 9 };
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[stored]] } as never);
      const res = await post(valid());
      expect(res.status).toBe(201);
      expect(res.body).toEqual(stored);
    });

    it('a database failure is reported without its detail', async () => {
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'relation "UserCaseHighlightPrefs" does not exist' } as never);
      expect((await post(valid())).body).toEqual({ msg: -1, value: 'Could not save the highlight preferences' });
      db.executeRef.mockResolvedValueOnce({ success: false, error: 'connection refused 10.0.0.5' } as never);
      expect((await get({ nCaseid: CASE })).body).toEqual({ msg: -1, value: 'Could not read the highlight preferences' });
    });
  });

  // Case Users Import / Export (owner 2026-12-10): both routes are gated by CaseAdminMiddleware on nCaseid (body / query)
  // and validated before the database; the export answers only the seven documented fields of each row.
  describe('members/bulk-add and members/export', () => {
    const REQ = 'abababab-abab-4bab-8bab-abababababab';
    const row = (n = 2, more: object = {}) => ({ n, e: `p${n}@example.test`, t: 'Claimant', r: '', d: '', ...more });
    const valid = (more: object = {}) => ({ nCaseid: CASE, bDryRun: true, cRequestId: REQ, cFile: 'people.xlsx', jRows: [row()], ...more });
    const post = (body: object) => request(app.getHttpServer()).post('/team-setup/members/bulk-add')
      .set('Cookie', `access_token=${token()}`).send(body);
    const get = (query: object) => request(app.getHttpServer()).get('/team-setup/members/export')
      .set('Cookie', `access_token=${token()}`).query(query);
    // Earlier 400 tests (teambuilder default role) queue lookups the validation pipe never reaches; clearAllMocks keeps
    // queued answers, so start these from the default answer (no Case Admin row).
    beforeEach(() => {
      serviceRows.mockReset();
      serviceRows.mockImplementation((async () => ({ success: true, data: [] })) as never);
    });

    it('refuses a caller who is neither super admin nor Case Admin of the case, before the function', async () => {
      const res = await post(valid());
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'Case Admin rights required' });
      expect(db.rowQuery).toHaveBeenCalledWith(expect.any(String), expect.arrayContaining([CASE, USER]));
      const ex = await get({ nCaseid: CASE });
      expect(ex.status).toBe(403);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('runs the function for a Case Admin of the case, as the signed-in user, never a forged one', async () => {
      caseAdminNow = true;
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, n: 2, e: 'p2@example.test', nUserid: null, cName: null, cTeam: 'Claimant', cRole: 'Default User', cStatus: 'ready', bReplay: false }]] } as never);
      const res = await post(valid({ nMasterid: FORGED }));
      expect(res.status).toBe(201);
      expect(res.body).toEqual({ msg: 1, bReplay: false, rows: [{ n: 2, e: 'p2@example.test', nUserid: null, cName: null, cTeam: 'Claimant', cRole: 'Default User', cStatus: 'ready' }] });
      expect(db.executeRef).toHaveBeenCalledWith('case_members_bulk_add', expect.objectContaining({ nCaseid: CASE, nMasterid: USER, bSuper: false }));
    });

    it.each([
      ['no case id', { nCaseid: undefined }],
      ['a case id that is not a UUID', { nCaseid: 'case-1' }],
      ['no request id', { cRequestId: undefined }],
      ['no rows', { jRows: [] }],
      ['501 rows', { jRows: Array.from({ length: 501 }, (_, i) => row(i + 2)) }],
      ['rows that are not a list', { jRows: { n: 2 } }],
      ['a row with an unknown field', { jRows: [row(2, { password: 'x' })] }],
      ['a row without an email', { jRows: [row(2, { e: undefined })] }],
      ['a row number that is not a whole number', { jRows: [row(2, { n: 2.5 })] }],
      ['an email longer than 320', { jRows: [row(2, { e: `${'a'.repeat(320)}@x.y` })] }],
      ['a day longer than 40', { jRows: [row(2, { d: '1'.repeat(41) })] }],
      ['bDryRun that is not true or false', { bDryRun: 'yes' }],
      ['a field the route does not know', { bSuper: true }],
    ])('refuses %s with a 400 before the function', async (_label, change) => {
      admin = true;
      const res = await post({ ...valid(), ...change });
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('export refuses a request without a case id with a 400', async () => {
      admin = true;
      const res = await get({});
      expect(res.status).toBe(400);
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('export answers exactly the seven fields of each row, even when the function row carries more', async () => {
      admin = true;
      db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, cFname: 'Ann', cLname: 'A', cEmail: 'a@example.test', cTeam: 'Claimant',
        cRole: 'Default User', dAccessEnd: null, nChanges: 0, cPassword: '$2b$10$hash', nUserid: TARGET }]] } as never);
      const res = await get({ nCaseid: CASE });
      expect(res.status).toBe(200);
      expect(res.body.msg).toBe(1);
      expect(typeof res.body.cTimezone).toBe('string');
      expect(res.body.rows.map((r: object) => Object.keys(r).sort())).toEqual([['cEmail', 'cFname', 'cLname', 'cRole', 'cTeam', 'dAccessEnd', 'nChanges']]);
      expect(JSON.stringify(res.body)).not.toContain('hash');
      expect(db.executeRef).toHaveBeenCalledWith('case_members_export', { nCaseid: CASE, nMasterid: USER, bSuper: true });
    });
  });
});

// Case Users Import / Export: main.ts installs HttpErrorFilter, which rewraps a thrown error's body. The routes answer a
// refusal (403 / 400 / 500 from the service) with the status and the service's own { msg -1, value } body instead, as
// accesslimit does (Task 30 R3), so the screen can read value.
describe('members routes keep the { msg -1, value } body of a refusal', () => {
  const { TeamSetupController } = require('./team-setup.controller');
  const { BadRequestException, ForbiddenException, InternalServerErrorException } = require('@nestjs/common');
  const resStub = () => { const res: any = { status: jest.fn(() => res) }; return res; };
  const ctl = (fail: unknown, ok: unknown = { msg: 1 }) => new TeamSetupController({
    bulkAddMembers: jest.fn(async () => { if (fail) throw fail; return ok; }),
    exportMembers: jest.fn(async () => { if (fail) throw fail; return ok; }),
  } as any);

  it.each([
    [new ForbiddenException({ msg: -1, value: 'Not allowed' }), 403],
    [new BadRequestException({ msg: -1, value: 'Invalid request' }), 400],
    [new InternalServerErrorException({ msg: -1, value: 'Could not import the people' }), 500],
  ])('bulk-add and export answer %s with its status and body', async (error: any, status) => {
    for (const call of ['bulkAddMembers', 'exportMembers']) {
      const res = resStub();
      await expect((ctl(error) as any)[call]({}, {}, res)).resolves.toEqual(error.getResponse());
      expect(res.status).toHaveBeenCalledWith(status);
    }
  });

  it('an answer is passed on as it is, with no status change', async () => {
    const res = resStub();
    await expect(ctl(null, { msg: 1, bReplay: false, rows: [] }).bulkAddMembers({}, {}, res)).resolves.toEqual({ msg: 1, bReplay: false, rows: [] });
    expect(res.status).not.toHaveBeenCalled();
  });

  it('an error that is not an HTTP answer is thrown on', async () => {
    const res = resStub();
    await expect(ctl(new Error('boom')).exportMembers({}, {}, res)).rejects.toThrow('boom');
    expect(res.status).not.toHaveBeenCalled();
  });
});
