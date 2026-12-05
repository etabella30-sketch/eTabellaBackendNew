import * as os from 'os';
import * as path from 'path';
import { caseFileAccess, caseOfAssetPath, KEY_CASE_ACCESS_SQL } from './case-file-access';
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
  });
});
