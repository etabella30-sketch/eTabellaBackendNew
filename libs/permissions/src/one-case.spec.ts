import { CASE_OF_REF_SQL, CASE_REF_MAX_ELEMENTS } from './case-access-limit';
import { oneCaseOf } from './one-case';

/** Documents card: the one case every id of a body is in, or 'none' / 'down'. */
const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const SEC_A = '5a5a5a5a-5a5a-4a5a-8a5a-5a5a5a5a5a5a';
const SEC_B = '5b5b5b5b-5b5b-4b5b-8b5b-5b5b5b5b5b5b';
const BUN_A = '6a6a6a6a-6a6a-4a6a-8a6a-6a6a6a6a6a6a';
const BUN_B = '6b6b6b6b-6b6b-4b6b-8b6b-6b6b6b6b6b6b';
const DOC_A = '7a7a7a7a-7a7a-4a7a-8a7a-7a7a7a7a7a7a';
const NOWHERE = '99999999-9999-4999-8999-999999999999';

const OF: Record<string, Record<string, string>> = {
  [CASE_OF_REF_SQL.section]: { [SEC_A]: A, [SEC_B]: B },
  [CASE_OF_REF_SQL.bundle]: { [BUN_A]: A, [BUN_B]: B },
  [CASE_OF_REF_SQL.bundleDetail]: { [DOC_A]: A.toUpperCase() },
};
const db = (down = false) => ({
  rowQuery: jest.fn(async (sql: string, p: any[]) => {
    if (down) return { success: false };
    const c = OF[sql]?.[p[0]];
    return { success: true, data: c ? [{ nCaseid: c }] : [] };
  }),
});

describe('oneCaseOf', () => {
  it('the case named and every id in it: that case, lower case', async () => {
    expect(await oneCaseOf(db(), { nCaseid: A, nSectionid: SEC_A, nBundleid: BUN_A, nBundledetailid: DOC_A })).toBe(A);
    expect(await oneCaseOf(db(), { nBundledetailid: DOC_A })).toBe(A);
  });

  it('a parent folder, a destination section or folder of another case: none', async () => {
    for (const more of [{ nParentBundleid: BUN_B }, { nToSectionid: SEC_B }, { nToBundleid: BUN_B }]) {
      expect(await oneCaseOf(db(), { nCaseid: A, nSectionid: SEC_A, ...more })).toBe('none');
    }
    expect(await oneCaseOf(db(), { nCaseid: A, nToSectionid: SEC_A, nToBundleid: BUN_A })).toBe(A);
  });

  it('an id in no case, no id at all, or two cases: none', async () => {
    expect(await oneCaseOf(db(), { nCaseid: A, nSectionid: NOWHERE })).toBe('none');
    expect(await oneCaseOf(db(), { cFilename: 'x' })).toBe('none');
    expect(await oneCaseOf(db(), { nCaseid: A, nSectionid: SEC_B })).toBe('none');
  });

  it('a list longer than the scan reads: none, before any look-up', async () => {
    const d = db();
    const jCaseids = Array.from({ length: CASE_REF_MAX_ELEMENTS + 1 }, () => A);
    expect(await oneCaseOf(d, { nSectionid: SEC_A, jCaseids })).toBe('none');
    expect(d.rowQuery).not.toHaveBeenCalled();
  });

  it('a database error: down', async () => {
    expect(await oneCaseOf(db(true), { nCaseid: A, nSectionid: SEC_A })).toBe('down');
  });
});
