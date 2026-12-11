import { ForbiddenException, ServiceUnavailableException } from '@nestjs/common';
import { CASE_KEY_DENIED, CASE_KEY_SQL, DOCS_SERVICE_KEYS, VIEW_CASE_KEY, assertCaseKeys, isReplaceTarget } from './case-keys';

/**
 * Documents card S2 (plan 2026-12-11-documents-card, owner D4 (a)): the services outside coreapi (upload, pagination,
 * hyperlink) check the function's key with the same rule as coreapi: View case first, then each key, through
 * et_my_case_allows; a database error refuses with "Try again" and never lets anyone through.
 */
const CASE = '33333333-3333-4333-8333-333333333333';
const ME = '11111111-1111-4111-8111-111111111111';

function dbWith(on: string[], success = true) {
  return { rowQuery: jest.fn(async (_sql: string, params: any[]) => ({ success, data: [{ ok: on.includes(params[2]) }] })) };
}
async function refusal(p: Promise<unknown>) {
  try { await p; } catch (e) { return e; }
  throw new Error('expected a refusal');
}

describe('assertCaseKeys', () => {
  it('resolves when View case and every key are on, asking View case first and then each key, by the one SQL', async () => {
    const db = dbWith([VIEW_CASE_KEY, DOCS_SERVICE_KEYS.PAGINATE]);
    await expect(assertCaseKeys(db, CASE, ME, [DOCS_SERVICE_KEYS.PAGINATE])).resolves.toBeUndefined();
    expect(db.rowQuery.mock.calls).toEqual([
      [CASE_KEY_SQL, [CASE, ME, VIEW_CASE_KEY]],
      [CASE_KEY_SQL, [CASE, ME, DOCS_SERVICE_KEYS.PAGINATE]],
    ]);
  });

  it('a key that is off: 403 with the sentence (as value and message), the code and the key', async () => {
    const e = await refusal(assertCaseKeys(dbWith([VIEW_CASE_KEY]), CASE, ME, [DOCS_SERVICE_KEYS.STOP_PAGINATION]));
    expect(e).toBeInstanceOf(ForbiddenException);
    const s = CASE_KEY_DENIED[DOCS_SERVICE_KEYS.STOP_PAGINATION];
    expect((e as ForbiddenException).getResponse()).toEqual({
      msg: -1, value: s, message: s, cCode: 'permission_denied', cKey: DOCS_SERVICE_KEYS.STOP_PAGINATION,
    });
  });

  it('View case off is the refusal, whatever the other keys', async () => {
    const e = await refusal(assertCaseKeys(dbWith(Object.values(DOCS_SERVICE_KEYS)), CASE, ME, [DOCS_SERVICE_KEYS.AUTO_HYPERLINK]));
    expect((e as ForbiddenException).getResponse()).toEqual(expect.objectContaining({ cKey: VIEW_CASE_KEY }));
  });

  it('a missing or malformed case or person id refuses without asking the database', async () => {
    for (const [c, u] of [[undefined, ME], [CASE, ''], ['x', ME], [CASE, 42]] as const) {
      const db = dbWith([VIEW_CASE_KEY, DOCS_SERVICE_KEYS.PAGINATE]);
      const e = await refusal(assertCaseKeys(db, c, u, [DOCS_SERVICE_KEYS.PAGINATE]));
      expect(e).toBeInstanceOf(ForbiddenException);
      expect(db.rowQuery).not.toHaveBeenCalled();
    }
  });

  it('a failed or thrown read is 503 "Try again" (fail closed), with no database text', async () => {
    const failed = await refusal(assertCaseKeys(dbWith([], false), CASE, ME, [DOCS_SERVICE_KEYS.PAGINATE]));
    expect(failed).toBeInstanceOf(ServiceUnavailableException);
    expect((failed as ServiceUnavailableException).getResponse()).toEqual({ msg: -1, value: 'Try again' });
    const thrown = await refusal(assertCaseKeys({ rowQuery: jest.fn().mockRejectedValue(new Error('relation "x" secret')) }, CASE, ME, []));
    expect(thrown).toBeInstanceOf(ServiceUnavailableException);
  });

  it('every key has its sentence', () => {
    for (const key of [VIEW_CASE_KEY, ...Object.values(DOCS_SERVICE_KEYS)]) expect(CASE_KEY_DENIED[key]).toMatch(/^You do not have permission to /);
  });
});

describe('isReplaceTarget (complete-upload replaces a document only when it names one)', () => {
  it('an existing document id is a replace', () => {
    expect(isReplaceTarget('44444444-4444-4444-8444-444444444444')).toBe(true);
  });
  it.each([undefined, null, '', '0', 0, 'null', 'undefined', '00000000-0000-0000-0000-000000000000'])('%p is a new upload', (v) => {
    expect(isReplaceTarget(v)).toBe(false);
  });
  it('anything else that is not a document id is treated as a replace (it is refused later, never let through as new)', () => {
    expect(isReplaceTarget('not-an-id')).toBe(true);
  });
});
