import {
  CaseAccessAssignmentRoute,
  caseAccessAssignmentRouteOf,
  CASE_ACCESS_CHECK_UNAVAILABLE_CODE,
  CASE_ACCESS_ENDED_CODE,
  CASE_ACCESS_ENDED_MESSAGE,
  CASE_ACCESS_MEMBERSHIP_BATCH_SQL,
  CASE_ACCESS_STATE_BATCH_SQL,
  CASE_ACCESS_REVOKED_CODE,
  CASE_ACCESS_REVOKED_MESSAGE,
  CASE_OF_REF_SQL,
  CASE_OF_REFS_SQL,
  CASE_REF_KEYS,
  collectCaseRefs,
  scanCaseRefs,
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

  it.each([[''], ['null'], ['undefined'], ['0'], [0], [null], ['not-a-uuid'], [{ id: A }]])(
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

  it('a document case is its section case, or with no section its bundle section case (the upload and download rule)', () => {
    expect(CASE_OF_REF_SQL.bundleDetail).toContain('LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."nBundleid"');
    expect(CASE_OF_REF_SQL.bundleDetail).toContain('JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(b."nSectionid", bm."nSectionid")');
    expect(CASE_OF_REF_SQL.bundleDetail).toContain('WHERE b."nBundledetailid" = $1::uuid');
  });

  it('every SQL constant is one read-only SELECT', () => {
    for (const sql of [...Object.values(CASE_OF_REF_SQL), ...Object.values(CASE_OF_REFS_SQL), CASE_ACCESS_STATE_BATCH_SQL]) {
      expect(sql.trimStart().startsWith('SELECT')).toBe(true);
      expect(sql).not.toMatch(/;|\bINSERT\b|\bUPDATE\b|\bDELETE\b/i);
    }
  });

  it('the state query takes the user and the case and returns bMember and bEnded', () => {
    expect(CASE_ACCESS_STATE_BATCH_SQL).toContain('$1');
    expect(CASE_ACCESS_STATE_BATCH_SQL).toContain('$2');
    expect(CASE_ACCESS_STATE_BATCH_SQL).toContain('"bMember"');
    expect(CASE_ACCESS_STATE_BATCH_SQL).toContain('"bEnded"');
    expect(CASE_ACCESS_STATE_BATCH_SQL).toContain('public.et_case_access_ended');
  });

  describe('batched look-ups (security review S3 item 1)', () => {
    const params = (sql: string) => [...new Set([...sql.matchAll(/\$(\d+)/g)].map(m => m[1]))].sort();

    it('the state batch: $1 the user, $2 one uuid[] of cases; one row per element in its order with the case, bMember and bEnded', () => {
      const sql = CASE_ACCESS_STATE_BATCH_SQL;
      expect(sql.trimStart().startsWith('SELECT')).toBe(true);
      expect(sql).not.toMatch(/;|\bINSERT\b|\bUPDATE\b|\bDELETE\b|\$\{/i);
      expect(params(sql)).toEqual(['1', '2']);
      expect(sql).toContain('FROM unnest($2::uuid[]) WITH ORDINALITY AS ids(id, ord)');
      expect(sql).toMatch(/ORDER BY ids\.ord$/);
      expect(sql).toContain('ids.id::text AS "nCaseid"');
      // Task 30 R1 (owner 2026-12-06 "Yes, block all"): only an ACTIVE row is a membership.
      expect(sql).toContain(`EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nUserid" = $1::uuid AND tr."nCaseid" = ids.id AND tr."cStatus" = 'A') AS "bMember"`);
      expect(sql).toContain('public.et_case_access_ended($1::uuid, ids.id) AS "bEnded"');
    });

    it('Task 30 fix round 1 (C1): bRevoked = rows in the case and none active; a session assignment does not change it', () => {
      const sql = CASE_ACCESS_STATE_BATCH_SQL;
      expect(sql).toContain(
        '(EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nUserid" = $1::uuid AND tr."nCaseid" = ids.id) ' +
        `AND NOT EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nUserid" = $1::uuid AND tr."nCaseid" = ids.id AND tr."cStatus" = 'A')) AS "bRevoked"`);
      // An inactive row is treated exactly like no row: the assignment exception lives in the allow-listed routes and
      // the own-work helpers, never in the case-wide verdict (controller ruling 2026-12-06).
      expect(sql).not.toContain('RSessionDetail');
      expect(sql).not.toContain('RSessionMaster');
    });

    it('a child batch per kind runs that kind\'s CASE_OF_REF_SQL unchanged for each element of $1 (LATERAL), one row per element in its order', () => {
      expect(Object.keys(CASE_OF_REFS_SQL).sort()).toEqual(Object.keys(CASE_OF_REF_SQL).sort());
      expect(Object.isFrozen(CASE_OF_REFS_SQL)).toBe(true);
      for (const [kind, one] of Object.entries(CASE_OF_REF_SQL)) {
        expect([kind, one.split('$1::uuid').length]).toEqual([kind, 2]); // exactly one id slot to fill
        expect([kind, /\b(ids|hit)\b/.test(one)]).toEqual([kind, false]); // the wrapper's names cannot clash
        const many = CASE_OF_REFS_SQL[kind as keyof typeof CASE_OF_REFS_SQL];
        expect(many).toBe(
          'SELECT ids.id::text AS "nRefid", hit."nCaseid" AS "nCaseid" FROM unnest($1::uuid[]) WITH ORDINALITY AS ids(id, ord) ' +
          `LEFT JOIN LATERAL (${one.replace('$1::uuid', 'ids.id')}) hit ON true ORDER BY ids.ord`,
        );
        expect(params(many)).toEqual(['1']);
      }
    });
  });

  it('exports the response codes', () => {
    expect(CASE_ACCESS_ENDED_CODE).toBe('case_access_ended');
    expect(CASE_ACCESS_ENDED_MESSAGE).toBe('Your access to this case has ended.');
    expect(CASE_ACCESS_CHECK_UNAVAILABLE_CODE).toBe('check_unavailable');
    expect(CASE_ACCESS_REVOKED_CODE).toBe('case_access_revoked');
    expect(CASE_ACCESS_REVOKED_MESSAGE).toBe('You do not have access to this case.');
  });
});

describe('collectCaseRefs canonical forms', () => {
  const U = A.toUpperCase();
  const plain = [{ kind: 'case', id: A }];
  it('reads an array value (nCaseid[]=...)', () => {
    expect(collectCaseRefs({ nCaseid: [A] })).toEqual(plain);
  });
  it('reads braced, hyphen-less, upper-case and padded text', () => {
    expect(collectCaseRefs({ nCaseid: `{${A}}` })).toEqual(plain);
    expect(collectCaseRefs({ nCaseid: A.replace(/-/g, '') })).toEqual(plain);
    expect(collectCaseRefs({ nCaseid: U })).toEqual(plain);
    expect(collectCaseRefs({ nCaseid: ` {${U.replace(/-/g, '')}} ` })).toEqual(plain);
  });
  it('reads jCaseids sent as JSON text, and a JSON array on nCaseid', () => {
    expect(collectCaseRefs({ jCaseids: JSON.stringify([A, A2]) })).toEqual([{ kind: 'case', id: A }, { kind: 'case', id: A2 }]);
    expect(collectCaseRefs({ nCaseid: JSON.stringify([A]) })).toEqual(plain);
    expect(collectCaseRefs({ jCaseids: '[not json' })).toEqual([]);
  });
  it('reads every element of an array on a child key', () => {
    expect(collectCaseRefs({ nSesid: [A, B] })).toEqual([{ kind: 'session', id: A }, { kind: 'session', id: B }]);
  });
  const many = (n: number) => Array.from({ length: n }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`);
  it('reports overflow for 501 elements (array or JSON text), never silently cutting', () => {
    expect(scanCaseRefs({ jCaseids: many(501) }).overflow).toBe(true);
    expect(scanCaseRefs({ jCaseids: JSON.stringify(many(501)) }).overflow).toBe(true);
    expect(scanCaseRefs({ nSesid: many(501) }).overflow).toBe(true);
  });
  it('reads exactly 500 elements in full with no overflow', () => {
    const scan = scanCaseRefs({ jCaseids: many(500) });
    expect(scan.overflow).toBe(false);
    expect(scan.refs).toHaveLength(500);
    expect(collectCaseRefs({ jCaseids: many(500) })).toHaveLength(500);
  });
  it.each([[''], ['null'], ['0'], [0], ['abc'], ['{}'], [[['x']]]])('still ignores %p', value => {
    expect(collectCaseRefs({ nCaseid: value })).toEqual([]);
  });
});

describe('CaseAccessAssignmentRoute (Task 30 fix round 1, C1)', () => {
  it('marks a handler with its reason; an unmarked handler, a missing handler and a blank reason read as not marked', () => {
    class Routes {
      @CaseAccessAssignmentRoute('live session read through the session gate')
      marked(): void { /* route */ }
      plain(): void { /* route */ }
    }
    expect(caseAccessAssignmentRouteOf(Routes.prototype.marked)).toBe('live session read through the session gate');
    expect(caseAccessAssignmentRouteOf(Routes.prototype.plain)).toBeNull();
    expect(caseAccessAssignmentRouteOf(undefined)).toBeNull();
    expect(() => CaseAccessAssignmentRoute('  ')).toThrow();
  });
});

describe('CASE_ACCESS_MEMBERSHIP_BATCH_SQL (Task 30 fix round 1, I1: the switch off reads membership only)', () => {
  it('is the full text with the limit test replaced by the constant false: same columns, same membership and revoked tests', () => {
    expect(CASE_ACCESS_MEMBERSHIP_BATCH_SQL).not.toContain('et_case_access_ended');
    expect(CASE_ACCESS_MEMBERSHIP_BATCH_SQL).toBe(
      CASE_ACCESS_STATE_BATCH_SQL.replace('public.et_case_access_ended($1::uuid, ids.id) AS "bEnded"', 'false AS "bEnded"'));
    expect(CASE_ACCESS_MEMBERSHIP_BATCH_SQL).not.toBe(CASE_ACCESS_STATE_BATCH_SQL);
  });
});
