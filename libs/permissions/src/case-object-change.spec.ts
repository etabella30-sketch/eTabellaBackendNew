import {
  CASE_OBJECTS_ACCESS_SQL,
  CASE_OBJECTS_MAX_IDS,
  caseObjectsVerdict,
  isObjectId,
  objectIdList,
} from './case-object-change';

const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const X = '11111111-1111-4111-8111-111111111111';
const Y = '22222222-2222-4222-8222-222222222222';
const NIL = '00000000-0000-0000-0000-000000000000';

const row = (nRefid: string, nCaseid: string | null, extra: Record<string, unknown> = {}) =>
  ({ nRefid, nCaseid, bAdmin: false, bMember: true, bEnded: false, ...extra });

describe('case-object-change: who may change an object a request names by id', () => {
  it('every kind resolves the object\'s case per id, with the active-membership, admin and ended tests', () => {
    for (const [kind, sql] of Object.entries(CASE_OBJECTS_ACCESS_SQL)) {
      expect({ kind, unnest: sql.includes('FROM unnest($2::uuid[]) AS i(id)') }).toEqual({ kind, unnest: true });
      expect(sql).toContain('LEFT JOIN LATERAL');
      expect(sql).toContain(`tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'`);
      expect(sql).toContain(`u."isAdmin" = true`);
      // The ended test never stands alone: it is only computed for a resolved case and read beside bMember.
      expect(sql).toContain(`(t."nCaseid" IS NOT NULL AND public.et_case_access_ended($1::uuid, t."nCaseid")) AS "bEnded"`);
    }
    expect(CASE_OBJECTS_ACCESS_SQL.issue).toContain('COALESCE(im."nCaseid", ic."nCaseid")');
    expect(CASE_OBJECTS_ACCESS_SQL.uploadRow).toContain('JOIN "UploadMaster" um ON um."nUPid" = ud."nUPid"');
    expect(CASE_OBJECTS_ACCESS_SQL.presentSchedule).toContain('present."PMContact"');
  });

  it('isObjectId: a UUID other than the nil one', () => {
    expect(isObjectId(X)).toBe(true);
    expect(isObjectId(X.toUpperCase())).toBe(true);
    for (const bad of [NIL, '', null, undefined, 0, 'abc', `${X} `, [X], { X }]) expect(isObjectId(bad)).toBe(false);
  });

  it('objectIdList: 1..max object ids, de-duplicated and lower-cased; anything else is null', () => {
    expect(objectIdList([X, X.toUpperCase(), Y])).toEqual([X, Y]);
    for (const bad of [[], [X, 'abc'], [X, NIL], [X, null], X, `["${X}"]`, null, undefined, { 0: X }]) expect(objectIdList(bad)).toBeNull();
    expect(objectIdList(Array(CASE_OBJECTS_MAX_IDS).fill(X))).toEqual([X]);
    expect(objectIdList(Array(CASE_OBJECTS_MAX_IDS + 1).fill(X))).toBeNull();
  });

  it('allows an active member of every object\'s case and answers the distinct cases', () => {
    expect(caseObjectsVerdict([row(X, A), row(Y, A)], [X, Y], { refuseEnded: true })).toEqual({ allowed: true, isAdmin: false, cases: [A] });
    expect(caseObjectsVerdict([row(X, A.toUpperCase())], [X.toUpperCase()], { refuseEnded: true }).cases).toEqual([A]);
  });

  it('one refused object refuses the whole request', () => {
    const refusedBy = (rows: object[], ids = [X, Y], refuseEnded = true) => caseObjectsVerdict(rows as any, ids, { refuseEnded }).allowed;
    expect(refusedBy([row(X, A), row(Y, B, { bMember: false })])).toBe(false); // not on Y's case
    expect(refusedBy([row(X, A), row(Y, null, { bMember: false })])).toBe(false); // Y unknown or without a case
    expect(refusedBy([row(X, A), row(Y, null, { bMember: true })])).toBe(false); // a member flag without a case is not enough
    expect(refusedBy([row(X, A)])).toBe(false); // no row for Y
    expect(refusedBy([row(X, A), row(Y, A, { bEnded: true })])).toBe(false); // ended
    expect(refusedBy([row(X, A), row(Y, A, { bEnded: null })])).toBe(false); // ended test unanswered
    expect(refusedBy([row(X, A), row(Y, A, { bMember: null })])).toBe(false);
    expect(refusedBy([], [])).toBe(false); // nothing asked is not a yes
    expect(caseObjectsVerdict(null, [X], { refuseEnded: true }).allowed).toBe(false);
  });

  it('refuseEnded false leaves the ended test to the host (the JWT apps\' access-limit helper)', () => {
    expect(caseObjectsVerdict([row(X, A, { bEnded: true })], [X], { refuseEnded: false }).allowed).toBe(true);
  });

  it('a platform admin passes membership and ended, from the caller or else from the rows\' bAdmin', () => {
    const rows = [row(X, B, { bMember: false, bEnded: true }), row(Y, null, { bMember: false })];
    expect(caseObjectsVerdict(rows, [X, Y], { refuseEnded: true, isAdmin: true })).toEqual({ allowed: true, isAdmin: true, cases: [B] });
    const flagged = rows.map((r) => ({ ...r, bAdmin: true }));
    expect(caseObjectsVerdict(flagged, [X, Y], { refuseEnded: true }).allowed).toBe(true);
    // The caller's own answer wins over the rows: a non-admin token with admin rows is still a non-admin.
    expect(caseObjectsVerdict(flagged, [X, Y], { refuseEnded: true, isAdmin: false }).allowed).toBe(false);
  });

  it('an edge caller\'s case list is a ceiling for everyone, admins included', () => {
    const rows = [row(X, A), row(Y, B, { bAdmin: true })];
    expect(caseObjectsVerdict(rows, [X], { refuseEnded: true, caseScope: [A.toUpperCase()] }).allowed).toBe(true);
    expect(caseObjectsVerdict(rows, [X, Y], { refuseEnded: true, caseScope: [A] }).allowed).toBe(false);
    expect(caseObjectsVerdict(rows, [Y], { refuseEnded: true, caseScope: [A], isAdmin: true }).allowed).toBe(false);
    expect(caseObjectsVerdict([row(X, null)], [X], { refuseEnded: true, caseScope: [A], isAdmin: true }).allowed).toBe(false);
    expect(caseObjectsVerdict(rows, [X, Y], { refuseEnded: true, caseScope: 'membership', isAdmin: true }).allowed).toBe(true);
  });
});
