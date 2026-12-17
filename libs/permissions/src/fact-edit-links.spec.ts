import { DomainError, type RowQuery } from '@app/api-kernel';
import { FACT_LINKS_SQL } from './fact-create';
import {
  assertFactEditAllowed,
  FACT_EDIT_CHECK_FAILED,
  FACT_EDIT_REFUSED,
  FACT_EDIT_TARGET_SQL,
  factsheetSaveLinks,
  factsheetSaveShares,
  factUpdateLinks,
  factUpdateShares,
  type FactEditTargetRow,
  quickUpdateLinks,
} from './fact-edit-links';

const CASE = '11111111-1111-4111-8111-111111111111';
const ME = '22222222-2222-4222-8222-222222222222';
const FACT = '55555555-5555-4555-8555-555555555555';
const DOC = '33333333-3333-4333-8333-333333333333';
const DOC2 = '33333333-3333-4333-8333-333333333334';
const TASK = '66666666-6666-4666-8666-666666666666';
const CONTACT = '77777777-7777-4777-8777-777777777777';
const member = { userId: ME, isPlatformAdmin: false };
const admin = { userId: ME, isPlatformAdmin: true };
const none = { docs: [], tasks: [], contacts: [] };

const memberRow: FactEditTargetRow = { nCaseid: CASE, bOwner: false, bMember: true, bShared: true, jDocs: [], jTasks: [], jContacts: [] };
const assigneeOwn: FactEditTargetRow = { nCaseid: CASE, bOwner: true, bMember: false, bShared: false, jDocs: [], jTasks: [], jContacts: [] };

/** First call answers the target row, the second (when made) the link counts. */
function fakeDb(target: FactEditTargetRow[] | Error, counts: unknown[] | Error = [{ nDocs: 0, nTasks: 0, nContacts: 0 }]): RowQuery & { rows: jest.Mock } {
  const fn = jest.fn();
  if (target instanceof Error) fn.mockRejectedValueOnce(target); else fn.mockResolvedValueOnce(target);
  if (counts instanceof Error) fn.mockRejectedValueOnce(counts); else fn.mockResolvedValueOnce(counts);
  return { rows: fn };
}

async function caught(run: () => Promise<unknown>): Promise<DomainError> {
  try {
    await run();
  } catch (err) {
    return err as DomainError;
  }
  throw new Error('expected a refusal');
}

describe('link field readers of the fact edit routes', () => {
  it('factsheet/save: jFl [{b}], jTasks [{t}], jContacts [{c}] (JSON text, as the editor sends them); lower-cased, distinct', () => {
    expect(factsheetSaveLinks({
      jFl: JSON.stringify([{ b: DOC.toUpperCase(), Linktype: [] }, { b: DOC }, { b: null }]),
      jTasks: JSON.stringify([{ t: TASK }]),
      jContacts: JSON.stringify([{ c: CONTACT }]),
    })).toEqual({ docs: [DOC], tasks: [TASK], contacts: [CONTACT] });
    expect(factsheetSaveLinks({ jFl: '[]', jTasks: '[]', jContacts: '' })).toEqual(none);
  });

  it('factsheet/save: an unreadable list, an item that is not an object, or an id that is not a uuid is unreadable (null)', () => {
    expect(factsheetSaveLinks({ jFl: '{nope' })).toBeNull();
    expect(factsheetSaveLinks({ jFl: JSON.stringify([DOC]) })).toBeNull();
    expect(factsheetSaveLinks({ jTasks: JSON.stringify([{ t: 'x' }]) })).toBeNull();
    expect(factsheetSaveLinks({ jContacts: JSON.stringify({ c: CONTACT }) })).toBeNull();
  });

  it('quickfactupdate: jContacts is a list of contact ids (jsonb_array_elements_text)', () => {
    expect(quickUpdateLinks({ jContacts: JSON.stringify([CONTACT, null]) })).toEqual({ docs: [], tasks: [], contacts: [CONTACT] });
    expect(quickUpdateLinks({})).toEqual(none);
    expect(quickUpdateLinks({ jContacts: JSON.stringify([{ c: CONTACT }]) })).toBeNull();
  });

  it('coreapi factupdate: jC contacts, jT tasks, jL [[nFMLid, nBundledetailid, ...]]: a document only where a NEW link is written (nFMLid null)', () => {
    expect(factUpdateLinks({
      jC: JSON.stringify([CONTACT]),
      jT: JSON.stringify([TASK]),
      jL: JSON.stringify([[null, DOC, []], ['88888888-8888-4888-8888-888888888888', DOC2, []]]),
    })).toEqual({ docs: [DOC], tasks: [TASK], contacts: [CONTACT] });
    expect(factUpdateLinks({ jL: JSON.stringify([DOC]) })).toBeNull();
    expect(factUpdateLinks({ jL: JSON.stringify([[null, 'x']]) })).toBeNull();
  });
});

describe('FACT_EDIT_TARGET_SQL', () => {
  it('reads the fact case, owner, active membership, any share to someone else, and the links it already has', () => {
    expect(FACT_EDIT_TARGET_SQL).toContain('FROM "FactMaster" f WHERE f."nFSid" = $1::uuid');
    expect(FACT_EDIT_TARGET_SQL).toContain('f."nUserid" = $2::uuid');
    expect(FACT_EDIT_TARGET_SQL).toContain('tr."nCaseid" = f."nCaseid" AND tr."nUserid" = $2::uuid AND tr."cStatus" = \'A\'');
    expect(FACT_EDIT_TARGET_SQL).toContain('"FMShared" s WHERE s."nFSid" = f."nFSid" AND s."nUserid" IS DISTINCT FROM f."nUserid"');
    expect(FACT_EDIT_TARGET_SQL).toContain('"FMLinks"');
    expect(FACT_EDIT_TARGET_SQL).toContain('"FMTasks"');
    expect(FACT_EDIT_TARGET_SQL).toContain('"FMContact"');
  });
});

describe('assertFactEditAllowed', () => {
  it('a member adding a document, task and contact of the fact case: one target read, then FACT_LINKS_SQL with the fact case', async () => {
    const db = fakeDb([memberRow], [{ nDocs: 1, nTasks: 1, nContacts: 1 }]);
    await expect(assertFactEditAllowed(db, member, FACT, { docs: [DOC], tasks: [TASK], contacts: [CONTACT] })).resolves.toBeUndefined();
    expect(db.rows).toHaveBeenNthCalledWith(1, FACT_EDIT_TARGET_SQL, [FACT, ME]);
    expect(db.rows).toHaveBeenNthCalledWith(2, FACT_LINKS_SQL, [CASE, ME, [DOC], [TASK], [CONTACT], false]);
  });

  it('a member adding a document of another case is refused (forbidden)', async () => {
    const db = fakeDb([memberRow], [{ nDocs: 0, nTasks: 0, nContacts: 0 }]);
    const err = await caught(() => assertFactEditAllowed(db, member, FACT, { docs: [DOC], tasks: [], contacts: [] }));
    expect([err.code, err.message]).toEqual(['forbidden', FACT_EDIT_REFUSED]);
  });

  it('a member adding a task they cannot edit, or a contact of another case, is refused', async () => {
    let err = await caught(() => assertFactEditAllowed(fakeDb([memberRow], [{ nDocs: 0, nTasks: 0, nContacts: 0 }]), member, FACT, { docs: [], tasks: [TASK], contacts: [] }));
    expect(err.code).toBe('forbidden');
    err = await caught(() => assertFactEditAllowed(fakeDb([memberRow], [{ nDocs: 0, nTasks: 0, nContacts: 0 }]), member, FACT, { docs: [], tasks: [], contacts: [CONTACT] }));
    expect(err.code).toBe('forbidden');
  });

  it('links the fact already has are not re-checked (the editor sends its full lists): no FACT_LINKS_SQL when nothing is added', async () => {
    const db = fakeDb([{ ...memberRow, jDocs: [DOC], jTasks: [TASK.toUpperCase()], jContacts: [CONTACT] }]);
    await expect(assertFactEditAllowed(db, member, FACT, { docs: [DOC], tasks: [TASK], contacts: [CONTACT] })).resolves.toBeUndefined();
    expect(db.rows).toHaveBeenCalledTimes(1);
  });

  it('only the added ids go to FACT_LINKS_SQL', async () => {
    const db = fakeDb([{ ...memberRow, jDocs: [DOC] }], [{ nDocs: 1, nTasks: 0, nContacts: 0 }]);
    await assertFactEditAllowed(db, member, FACT, { docs: [DOC, DOC2], tasks: [], contacts: [] });
    expect(db.rows).toHaveBeenNthCalledWith(2, FACT_LINKS_SQL, [CASE, ME, [DOC2], [], [], false]);
  });

  it('a platform admin passes $6 true (tasks) and still needs documents and contacts of the case', async () => {
    const db = fakeDb([{ ...memberRow, bMember: false }], [{ nDocs: 0, nTasks: 1, nContacts: 0 }]);
    const err = await caught(() => assertFactEditAllowed(db, admin, FACT, { docs: [DOC], tasks: [TASK], contacts: [] }));
    expect(err.code).toBe('forbidden');
    expect(db.rows).toHaveBeenNthCalledWith(2, FACT_LINKS_SQL, [CASE, ME, [DOC], [TASK], [], true]);
  });

  it('a session assignee (no active team row) may edit their own unshared fact with no link fields', async () => {
    const db = fakeDb([assigneeOwn]);
    await expect(assertFactEditAllowed(db, member, FACT, none)).resolves.toBeUndefined();
    expect(db.rows).toHaveBeenCalledTimes(1);
  });

  it('a session assignee is refused: someone else\'s fact, their own shared fact, or any link field (even one of the case)', async () => {
    for (const [row, links] of [
      [{ ...assigneeOwn, bOwner: false }, none],
      [{ ...assigneeOwn, bShared: true }, none],
      [assigneeOwn, { docs: [DOC], tasks: [], contacts: [] }],
      [assigneeOwn, { docs: [], tasks: [TASK], contacts: [] }],
      [assigneeOwn, { docs: [], tasks: [], contacts: [CONTACT] }],
      [{ ...assigneeOwn, jContacts: [CONTACT] }, { docs: [], tasks: [], contacts: [CONTACT] }],
    ] as const) {
      const db = fakeDb([row as FactEditTargetRow], [{ nDocs: 1, nTasks: 1, nContacts: 1 }]);
      const err = await caught(() => assertFactEditAllowed(db, member, FACT, links));
      expect(err.code).toBe('forbidden');
      expect(db.rows).toHaveBeenCalledTimes(1);
    }
  });

  it('unreadable links, a bad fact id, no caller, or an unknown fact are refused', async () => {
    expect((await caught(() => assertFactEditAllowed(fakeDb([memberRow]), member, FACT, null))).code).toBe('forbidden');
    expect((await caught(() => assertFactEditAllowed(fakeDb([memberRow]), member, 'x', none))).code).toBe('forbidden');
    expect((await caught(() => assertFactEditAllowed(fakeDb([memberRow]), null, FACT, none))).code).toBe('forbidden');
    expect((await caught(() => assertFactEditAllowed(fakeDb([]), member, FACT, none))).code).toBe('forbidden');
  });

  describe('Task 31 fix round 5 (R4-I2): the share list an edit writes', () => {
    const OTHER = '88888888-8888-4888-8888-888888888888';

    it('readers: coreapi factupdate jU is a list of user ids; factsheet/save jUsers counts only with bIsUserUpdated', () => {
      expect(factUpdateShares({ jU: JSON.stringify([OTHER.toUpperCase(), ME, OTHER]) })).toEqual([OTHER, ME]);
      expect(factUpdateShares({})).toEqual([]);
      expect(factUpdateShares({ jU: '[' })).toBeNull();
      expect(factUpdateShares({ jU: JSON.stringify([{ nUserid: OTHER }]) })).toBeNull();
      expect(factsheetSaveShares({ bIsUserUpdated: true, jUsers: JSON.stringify([{ nUserid: OTHER, bCanEdit: false }, ME]) })).toEqual([OTHER, ME]);
      expect(factsheetSaveShares({ bIsUserUpdated: false, jUsers: JSON.stringify([{ nUserid: OTHER }]) })).toBeUndefined();
      expect(factsheetSaveShares({ jUsers: JSON.stringify([{ nUserid: OTHER }]) })).toBeUndefined();
      expect(factsheetSaveShares({ bIsUserUpdated: true, jUsers: '{' })).toBeNull();
      expect(factsheetSaveShares({ bIsUserUpdated: true, jUsers: JSON.stringify([{ nUserid: 'x' }]) })).toBeNull();
    });

    it('a session assignee naming anyone but themself is refused, with no read after the target', async () => {
      for (const shares of [[OTHER], [ME, OTHER], null] as const) {
        const db = fakeDb([assigneeOwn]);
        const err = await caught(() => assertFactEditAllowed(db, member, FACT, none, shares as readonly string[] | null));
        expect(err.code).toBe('forbidden');
        expect(db.rows).toHaveBeenCalledTimes(1);
      }
    });

    it('a session assignee with an empty share list, or one naming only themself (any case), is served', async () => {
      for (const shares of [[], [ME], [ME.toUpperCase()], undefined] as const) {
        await expect(assertFactEditAllowed(fakeDb([assigneeOwn]), member, FACT, none, shares as readonly string[] | undefined)).resolves.toBeUndefined();
      }
    });

    it('a member (and a platform admin) is unchanged: the share list is not this rule\'s concern', async () => {
      await expect(assertFactEditAllowed(fakeDb([memberRow]), member, FACT, none, [OTHER])).resolves.toBeUndefined();
      await expect(assertFactEditAllowed(fakeDb([memberRow]), member, FACT, none, null)).resolves.toBeUndefined();
      await expect(assertFactEditAllowed(fakeDb([{ ...assigneeOwn }]), admin, FACT, none, [OTHER])).resolves.toBeUndefined();
    });
  });

  it('a failed look-up answers unavailable, never a pass', async () => {
    let err = await caught(() => assertFactEditAllowed(fakeDb(new Error('down')), member, FACT, none));
    expect([err.code, err.message]).toEqual(['unavailable', FACT_EDIT_CHECK_FAILED]);
    err = await caught(() => assertFactEditAllowed(fakeDb([memberRow], new Error('down')), member, FACT, { docs: [DOC], tasks: [], contacts: [] }));
    expect(err.code).toBe('unavailable');
    err = await caught(() => assertFactEditAllowed(fakeDb([memberRow], [{}]), member, FACT, { docs: [DOC], tasks: [], contacts: [] }));
    expect(err.code).toBe('forbidden');
  });
});
