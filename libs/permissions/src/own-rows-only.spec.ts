import { CASE_ACCESS_ASSIGNED_ONLY_KEY, ownMarkCursors, requestIsAssignedOnly } from './own-rows-only';

/*
 * Task 31 fix round 2 (re-review out of scope 4): inside the assigned session the 'session' scope list routes returned
 * FACTs (and doc links) shared with a caller who has no active team row (the SPs read owner OR shared). Q1 "team only"
 * applies inside the session too: such a caller gets their own rows only. ownMarkCursors keeps the marks cursor rows the
 * caller owns and narrows the issue (jFSids) and link (nFSid) cursors to those facts.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const F_MINE = 'f1111111-1111-4111-8111-111111111111';
const F_SHARED = 'f2222222-2222-4222-8222-222222222222';
const D_SHARED = 'd2222222-2222-4222-8222-222222222222';

const CURSORS = [
  [
    { nFSid: F_MINE, nUserid: ME, cFType: 'F' },
    { nFSid: F_SHARED, nUserid: OTHER, cFType: 'F' }, // shared with ME
    { nDocid: D_SHARED, nUserid: OTHER }, // a doc link shared with ME
    { nHid: 'h1', nUserid: ME.toUpperCase() }, // my quick mark
    { nFSid: 'f-no-owner' }, // no owner: dropped (fail closed)
  ],
  [
    { jFSids: [F_MINE, F_SHARED], nIssueid: 'i1' },
    { jFSids: JSON.stringify([F_SHARED]), nIssueid: 'i2' },
    { jFSids: JSON.stringify([F_MINE]), nIssueid: 'i3' },
  ],
  [
    { nFSid: F_MINE, nFMLid: 'l1' },
    { nFSid: F_SHARED, nFMLid: 'l2' },
    { nFMLid: 'l3' }, // no nFSid: kept here (a host narrows it with its own look-up)
  ],
  'tail',
];

describe('ownMarkCursors (Task 31 fix round 2, out of scope 4)', () => {
  it('keeps my rows, my facts in the issue list, and the links of my facts', () => {
    expect(ownMarkCursors(CURSORS, ME)).toEqual([
      [CURSORS[0][0], CURSORS[0][3]],
      [{ jFSids: [F_MINE], nIssueid: 'i1' }, { jFSids: JSON.stringify([F_MINE]), nIssueid: 'i3' }],
      [CURSORS[2][0], CURSORS[2][2]],
      'tail',
    ]);
  });

  it('a failure list, a non-list or an empty answer passes through', () => {
    const failure = [{ msg: -1, value: 'Failed ', error: 'x' }];
    expect(ownMarkCursors(failure, ME)).toBe(failure);
    expect(ownMarkCursors('x' as any, ME)).toBe('x');
    expect(ownMarkCursors([], ME)).toEqual([]);
  });

  it('no caller id: every marks row is dropped (fail closed)', () => {
    expect((ownMarkCursors(CURSORS, '') as any[])[0]).toEqual([]);
  });
});

describe('requestIsAssignedOnly', () => {
  it('reads the mark the case access interceptor sets', () => {
    expect(CASE_ACCESS_ASSIGNED_ONLY_KEY).toBe('etCaseAccessAssignedOnly');
    expect(requestIsAssignedOnly({ [CASE_ACCESS_ASSIGNED_ONLY_KEY]: true })).toBe(true);
    expect(requestIsAssignedOnly({ [CASE_ACCESS_ASSIGNED_ONLY_KEY]: 'true' })).toBe(false);
    expect(requestIsAssignedOnly(undefined)).toBe(false);
  });
});
