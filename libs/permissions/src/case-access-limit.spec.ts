import {
  CASE_ACCESS_CHECK_UNAVAILABLE_CODE,
  CASE_ACCESS_ENDED_CODE,
  CASE_ACCESS_ENDED_MESSAGE,
  CASE_ACCESS_STATE_SQL,
  CASE_OF_REF_SQL,
  CASE_REF_KEYS,
  collectCaseRefs,
} from './case-access-limit';

const A = '11111111-1111-4111-8111-111111111111';
const A2 = '22222222-2222-4222-8222-222222222222';
const B = '33333333-3333-4333-8333-333333333333';

describe('collectCaseRefs', () => {
  it('names a case by nCaseid', () => {
    expect(collectCaseRefs({ nCaseid: A })).toEqual([{ kind: 'case', id: A }]);
  });

  it('returns refs in key-table order, not object order', () => {
    expect(collectCaseRefs({ nBundledetailid: B, nCaseid: A })).toEqual([
      { kind: 'case', id: A },
      { kind: 'bundleDetail', id: B },
    ]);
  });

  it('reads jCaseids, keeping only UUID entries', () => {
    expect(collectCaseRefs({ jCaseids: [A, 'x', A2] })).toEqual([
      { kind: 'case', id: A },
      { kind: 'case', id: A2 },
    ]);
  });

  it.each([[''], ['null'], ['undefined'], ['0'], [0], [null], ['not-a-uuid'], [{ id: A }], [[A]]])(
    'ignores the value %p on nCaseid',
    value => {
      expect(collectCaseRefs({ nCaseid: value })).toEqual([]);
    },
  );

  it.each([[null], [undefined], [A], [[{ nCaseid: A }]], [42]])('returns [] for source %p', source => {
    expect(collectCaseRefs(source)).toEqual([]);
  });

  it('does not look into nested objects', () => {
    expect(collectCaseRefs({ filter: { nCaseid: A } })).toEqual([]);
  });

  it('ignores inherited keys', () => {
    expect(collectCaseRefs(Object.create({ nCaseid: A }))).toEqual([]);
  });

  it('removes duplicates, including the same id under two keys of one kind', () => {
    expect(collectCaseRefs({ nSesid: A, nSessionid: A })).toEqual([{ kind: 'session', id: A }]);
    expect(collectCaseRefs({ jCaseids: [A, A], nCaseid: A })).toEqual([{ kind: 'case', id: A }]);
  });

  it('maps every key to its kind', () => {
    const body = { nUPid: A, nPresentid: A, nExportid: A, nTaskid: A, nFactid: A, nFSid: A, nSessionid: A, nSesid: A, nSectionid: A, nBundleid: A, nBundledetailid: A, jCaseids: [A], nCaseid: A };
    expect(collectCaseRefs(body).map(r => r.kind)).toEqual(['case', 'bundleDetail', 'bundle', 'section', 'session', 'fact', 'task', 'export', 'present', 'upload']);
  });
});

describe('CASE_REF_KEYS and SQL constants', () => {
  it('has a kind for every key', () => {
    for (const kind of Object.values(CASE_REF_KEYS)) expect(typeof kind).toBe('string');
    expect(Object.keys(CASE_REF_KEYS).length).toBe(13);
  });

  it('has a look-up with $1 for every non-case kind', () => {
    const kinds = new Set(Object.values(CASE_REF_KEYS).filter(k => k !== 'case'));
    expect([...kinds].sort()).toEqual(Object.keys(CASE_OF_REF_SQL).sort());
    for (const sql of Object.values(CASE_OF_REF_SQL)) {
      expect(sql).toContain('$1');
      expect(sql).toContain('"nCaseid"');
    }
  });

  it('every SQL constant is one read-only SELECT', () => {
    for (const sql of [...Object.values(CASE_OF_REF_SQL), CASE_ACCESS_STATE_SQL]) {
      expect(sql.trimStart().startsWith('SELECT')).toBe(true);
      expect(sql).not.toMatch(/;|\bINSERT\b|\bUPDATE\b|\bDELETE\b/i);
    }
  });

  it('the state query takes the user and the case and returns bMember and bEnded', () => {
    expect(CASE_ACCESS_STATE_SQL).toContain('$1');
    expect(CASE_ACCESS_STATE_SQL).toContain('$2');
    expect(CASE_ACCESS_STATE_SQL).toContain('"bMember"');
    expect(CASE_ACCESS_STATE_SQL).toContain('"bEnded"');
    expect(CASE_ACCESS_STATE_SQL).toContain('public.et_case_access_ended');
  });

  it('exports the response codes', () => {
    expect(CASE_ACCESS_ENDED_CODE).toBe('case_access_ended');
    expect(CASE_ACCESS_ENDED_MESSAGE).toBe('Your access to this case has ended.');
    expect(CASE_ACCESS_CHECK_UNAVAILABLE_CODE).toBe('check_unavailable');
  });
});
