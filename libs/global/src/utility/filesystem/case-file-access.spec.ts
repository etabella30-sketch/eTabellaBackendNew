import * as os from 'os';
import * as path from 'path';
import { caseFileAccess, caseObjectKeyAccess, caseOfAssetPath, caseOfObjectKey, KEY_CASE_ACCESS_SQL, LEGACY_CASE_SQL } from './case-file-access';
import { resolveInside } from './safe-path';

/**
 * The batch and case-activity routes serve files under ASSETS that belong to one case
 * (doc/case<uuid>/...). After containment, the case is read from the resolved path and the caller
 * must be a member of it (or a global admin), with the download app's membership rule.
 */
describe('case-file-access', () => {
  const assets = path.join(os.tmpdir(), 'cfa-assets') + path.sep;
  const CASE = '11111111-2222-4333-8444-555555555555';
  const OTHER = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';
  const USER = '99999999-8888-4777-8666-555555555555';
  const at = (rel: string) => resolveInside(assets, rel) as string;

  describe('caseOfAssetPath', () => {
    it.each([
      [`doc/case${CASE}/Batch 1.xlsx`, CASE],
      [`doc/case${CASE}/Pagination_1.xlsx`, CASE],
      [`doc/case${CASE.toUpperCase()}/x.xlsx`, CASE],
      [`doc/case${CASE}/sub/x.xlsx`, CASE],
      // a climb that stays inside ASSETS is judged by where it lands, not by its first segments
      [`doc/case${CASE}/../case${OTHER}/x.xlsx`, OTHER],
    ])('%p belongs to case %p', (rel, expected) => {
      expect(caseOfAssetPath(assets, at(rel))).toBe(expected);
    });

    it.each([
      ['doc/x.xlsx'],
      ['x.xlsx'],
      ['doc/case1131/x.xlsx'],
      ['doc/caseA/x.xlsx'],
      [`doc/case${CASE}`],
      [`doc/case${CASE}x/y.xlsx`],
      [`other/case${CASE}/x.xlsx`],
      [`DOC/case${CASE}/x.xlsx`],
    ])('%p belongs to no case', (rel) => {
      expect(caseOfAssetPath(assets, at(rel))).toBeNull();
    });

    it('refuses a path outside the base and non-strings', () => {
      expect(caseOfAssetPath(assets, path.resolve(assets, '..', `doc/case${CASE}/x`))).toBeNull();
      expect(caseOfAssetPath(assets, null as any)).toBeNull();
      expect(caseOfAssetPath(undefined, at(`doc/case${CASE}/x`))).toBeNull();
    });
  });

  describe('caseFileAccess', () => {
    const db = (bAllowed: boolean | 'fail' | 'throw') => ({
      rowQuery: jest.fn(async () => {
        if (bAllowed === 'throw') throw new Error('db down');
        return bAllowed === 'fail' ? { success: false, error: 'x' } : { success: true, data: [{ bAllowed }] };
      }),
    });

    beforeEach(() => jest.spyOn(console, 'error').mockImplementation(() => undefined));
    afterEach(() => jest.restoreAllMocks());

    it('allows a member (or admin: the SQL decides) of the case the path names', async () => {
      const d = db(true);
      await expect(caseFileAccess(d, USER, assets, at(`doc/case${CASE}/x.xlsx`))).resolves.toEqual({ ok: true, nCaseid: CASE });
      expect(d.rowQuery).toHaveBeenCalledWith(KEY_CASE_ACCESS_SQL, [USER, CASE, null]);
    });

    it('refuses a non-member with 403', async () => {
      await expect(caseFileAccess(db(false), USER, assets, at(`doc/case${OTHER}/x.xlsx`))).resolves.toEqual({ ok: false, status: 403 });
    });

    it('refuses a path of no case with 403 and asks the database nothing', async () => {
      const d = db(true);
      await expect(caseFileAccess(d, USER, assets, at('doc/x.xlsx'))).resolves.toEqual({ ok: false, status: 403 });
      expect(d.rowQuery).not.toHaveBeenCalled();
    });

    it.each([[undefined], [''], ['not-a-uuid'], [42]])('refuses caller %p with 403 and asks nothing', async (who) => {
      const d = db(true);
      await expect(caseFileAccess(d, who as any, assets, at(`doc/case${CASE}/x.xlsx`))).resolves.toEqual({ ok: false, status: 403 });
      expect(d.rowQuery).not.toHaveBeenCalled();
    });

    it.each([['fail'], ['throw']])('answers 500 when the lookup %s', async (mode) => {
      await expect(caseFileAccess(db(mode as any), USER, assets, at(`doc/case${CASE}/x.xlsx`))).resolves.toEqual({ ok: false, status: 500 });
    });

    it('the membership SQL is the download app one: global admin or TeamRelation member', () => {
      expect(KEY_CASE_ACCESS_SQL).toContain('"isAdmin" = true');
      expect(KEY_CASE_ACCESS_SQL).toContain('"TeamRelation"');
    });

    // Behaviour is run on Postgres by assets/sql-migrations/2026-12-05b_ed_gate_sql.test.sql (scenarios S23-S26);
    // here the statement's shape pins the two conditions so removing either fails.
    describe('only active memberships and active accounts count (S2b)', () => {
      const sql = KEY_CASE_ACCESS_SQL.replace(/\s+/g, ' ');
      const member = sql.slice(sql.indexOf('WITH m AS'), sql.indexOf('), a AS'));
      const admin = sql.slice(sql.indexOf('), a AS'), sql.indexOf('SELECT ((SELECT a.b'));

      it('an inactive TeamRelation row is no membership', () => {
        expect(member).toMatch(/JOIN "TeamRelation" tr ON [^)]*tr\."cStatus" = 'A'/);
      });

      it('a member whose account is not active gets nothing', () => {
        expect(member).toMatch(/JOIN "UserMaster" um ON um\."nUserid" = tr\."nUserid" AND um\."cStatus" = 'A'/);
      });

      it('a global admin whose account is not active gets nothing', () => {
        expect(admin).toMatch(/"UserMaster" u WHERE u\."isAdmin" = true AND u\."cStatus" = 'A' AND u\."nUserid" = \$1::uuid/);
      });

      it('keeps the columns every consumer reads', () => {
        expect(sql).toContain('AS "bAllowed"');
        expect(sql).toContain('AS "bAdmin"');
        expect(sql).toContain('AS "aCases"');
      });
    });
  });

  describe('caseOfObjectKey (bucket keys, nothing resolved on disk)', () => {
    it.each([
      [`doc/case${CASE}/mail.msg`, CASE],
      [`doc/case${CASE}/12/Re hearing.msg`, CASE],
      [`doc/case${CASE}/100% final.msg`, CASE], // a bare % that is no escape is just a character
      [`doc/case${CASE}/a%20b.msg`, CASE], // an escape that decodes to an ordinary character is allowed
      [`doc/case${CASE.toUpperCase()}/x.msg`, CASE],
    ])('%s belongs to case %s', (key, expected) => {
      expect(caseOfObjectKey(key)).toEqual({ nCaseid: expected, nZnCaseid: null });
    });

    it.each([
      ['doc/case1131/x.msg', 1131],
      ['doc/case1/a/b.msg', 1],
      ['doc/case999999999/x.msg', 999999999],
    ])('%s is the legacy integer case %s (resolved later through CaseMaster.ZnCaseid)', (key, zn) => {
      expect(caseOfObjectKey(key)).toEqual({ nCaseid: null, nZnCaseid: zn });
    });

    it.each([
      ['exports/x.msg'],
      ['../x'],
      [`/doc/case${CASE}/x.msg`],
      [`doc/case${CASE}/`],
      [`doc/case${CASE}`],
      [`doc/case${CASE}/../case${OTHER}/x.msg`],
      [`doc/case${CASE}/./x.msg`],
      [`doc/case${CASE}//x.msg`],
      [`doc/case${CASE}/a\\..\\x.msg`],
      [`doc/case${CASE}/x\u0000.msg`],
      [`doc/case${CASE}/%2e%2e/case${OTHER}/x.msg`],
      [`doc/case${CASE}/%2E/x.msg`],
      [`doc/case${CASE}/..%2fcase${OTHER}%2fx.msg`],
      [`doc/case${CASE}/a%5cb.msg`],
      ['doc/case007/x.msg'], ['doc/case0/x.msg'], ['doc/case-1/x.msg'], ['doc/case1e3/x.msg'], ['doc/case 12/x.msg'],
      ['doc/case+12/x.msg'], ['doc/case12.0/x.msg'], ['doc/case1000000000/x.msg'], ['doc/case99999999999999999999/x.msg'],
      ['doc/case1131/'], ['doc/case1131/../case1085/x.msg'], ['doc/case1131/%2e%2e/x.msg'], ['/doc/case1131/x.msg'],
      [`doc/case${CASE}/` + 'a'.repeat(1100)],
      [undefined], [null], [42], [''],
    ])('%p is not a case key', (key) => {
      expect(caseOfObjectKey(key)).toBeNull();
    });
  });

  describe('caseObjectKeyAccess', () => {
    const db = (answer: { bAllowed: boolean; bAdmin?: boolean; aCases?: string[] } | 'fail' | 'throw') => ({
      rowQuery: jest.fn(async () => {
        if (answer === 'throw') throw new Error('db down');
        return answer === 'fail' ? { success: false, error: 'x' } : { success: true, data: [answer] };
      }),
    });
    const KEY = `doc/case${CASE}/mail.msg`;

    beforeEach(() => jest.spyOn(console, 'error').mockImplementation(() => undefined));
    afterEach(() => jest.restoreAllMocks());

    it('allows a member, with the Export / Download scope of the member cases', async () => {
      const d = db({ bAllowed: true, bAdmin: false, aCases: [CASE] });
      await expect(caseObjectKeyAccess(d, USER, KEY)).resolves.toEqual({ ok: true, nCaseid: CASE, scope: { bAdmin: false, nCaseids: [CASE] } });
      expect(d.rowQuery).toHaveBeenCalledWith(KEY_CASE_ACCESS_SQL, [USER, CASE, null]);
    });

    it('allows a global admin on no team (admin scope, no case)', async () => {
      await expect(caseObjectKeyAccess(db({ bAllowed: true, bAdmin: true, aCases: [] }), USER, KEY))
        .resolves.toEqual({ ok: true, nCaseid: CASE, scope: { bAdmin: true, nCaseids: [] } });
    });

    it('refuses a non-member with 403', async () => {
      await expect(caseObjectKeyAccess(db({ bAllowed: false, bAdmin: false, aCases: [] }), USER, `doc/case${OTHER}/x.msg`))
        .resolves.toEqual({ ok: false, status: 403 });
    });

    it.each([['exports/x.msg'], ['../x'], [`/doc/case${CASE}/x.msg`]])('answers 400 for %s and asks the database nothing', async (key) => {
      const d = db({ bAllowed: true, bAdmin: true });
      await expect(caseObjectKeyAccess(d, USER, key)).resolves.toEqual({ ok: false, status: 400 });
      expect(d.rowQuery).not.toHaveBeenCalled();
    });

    it.each([[undefined], ['not-a-uuid'], [42]])('refuses caller %p with 403 and asks nothing', async (who) => {
      const d = db({ bAllowed: true, bAdmin: true });
      await expect(caseObjectKeyAccess(d, who as any, KEY)).resolves.toEqual({ ok: false, status: 403 });
      expect(d.rowQuery).not.toHaveBeenCalled();
    });

    it.each([['fail'], ['throw']])('answers 500 when the lookup %s', async (mode) => {
      await expect(caseObjectKeyAccess(db(mode as any), USER, KEY)).resolves.toEqual({ ok: false, status: 500 });
    });

    describe('legacy integer keys doc/case<ZnCaseid>/...: resolved to exactly one case, then the same rule', () => {
      const INT_KEY = 'doc/case1131/mail.msg';
      /** CaseMaster.ZnCaseid -> uuid(s), then KEY_CASE_ACCESS_SQL answered by `access`. */
      const intDb = (cases: string[] | 'fail', access: { bAllowed: boolean; bAdmin?: boolean; aCases?: string[] } = { bAllowed: true, bAdmin: false, aCases: [CASE] }) => ({
        rowQuery: jest.fn(async (sql: string) => {
          if (sql === LEGACY_CASE_SQL) return cases === 'fail' ? { success: false, error: 'x' } : { success: true, data: [{ aCases: cases }] };
          return { success: true, data: [access] };
        }),
      });

      it('resolves the integer, then asks the shared rule about the resolved uuid only', async () => {
        const d = intDb([CASE]);
        await expect(caseObjectKeyAccess(d, USER, INT_KEY)).resolves.toEqual({ ok: true, nCaseid: CASE, scope: { bAdmin: false, nCaseids: [CASE] } });
        expect(d.rowQuery.mock.calls).toEqual([[LEGACY_CASE_SQL, [1131]], [KEY_CASE_ACCESS_SQL, [USER, CASE, null]]]);
      });

      it('a global admin who is on no team still gets the resolved case', async () => {
        await expect(caseObjectKeyAccess(intDb([CASE], { bAllowed: true, bAdmin: true, aCases: [] }), USER, INT_KEY))
          .resolves.toEqual({ ok: true, nCaseid: CASE, scope: { bAdmin: true, nCaseids: [] } });
      });

      it('refuses a non-member of the resolved case with 403', async () => {
        await expect(caseObjectKeyAccess(intDb([OTHER], { bAllowed: false, bAdmin: false, aCases: [] }), USER, INT_KEY))
          .resolves.toEqual({ ok: false, status: 403 });
      });

      it.each([['no case', []], ['two cases', [CASE, OTHER]]])('refuses an integer that names %s with 403, before the membership rule', async (_l, cases) => {
        const d = intDb(cases as string[], { bAllowed: true, bAdmin: true, aCases: [] });
        await expect(caseObjectKeyAccess(d, USER, INT_KEY)).resolves.toEqual({ ok: false, status: 403 });
        expect(d.rowQuery).toHaveBeenCalledTimes(1);
      });

      it('answers 500 when the integer cannot be resolved', async () => {
        await expect(caseObjectKeyAccess(intDb('fail'), USER, INT_KEY)).resolves.toEqual({ ok: false, status: 500 });
      });

      it('the resolver reads CaseMaster.ZnCaseid and returns at most two cases (enough to see "not exactly one")', () => {
        const sql = LEGACY_CASE_SQL.replace(/\s+/g, ' ');
        expect(sql).toContain('FROM "CaseMaster" c WHERE c."ZnCaseid" = $1::int');
        expect(sql).toContain('LIMIT 2');
      });
    });
  });
});
