import { Logger } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL, SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { ADMIN, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '@app/global/testing/case-object-world';
import { BundleCreationService } from './bundle-creation.service';

/*
 * Task 26 (C1 writes, audit §3.2): DELETE /bundles/saved-search hands nSearchid to public.et_savedsearch_delete, which
 * soft-deletes a saved search for its owner, in any case. A saved search belongs to a case (SavedSearch."nCaseid"),
 * so it takes Task 20 fix round 3 B2's rule before the SP: the token user (nMasterid, stamped by JwtMiddleware) must be
 * a platform admin, an ACTIVE member of the search's case, or its owner assigned to a session of that case
 * (SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL); then the access limit of that case. A refusal is a 403; nothing is
 * written. The SP's owner rule still runs after.
 */

const S_A = 'a2000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER
const S_OWN = 'a2000000-0000-4000-8000-0000000000a2'; // CASE_A, owner CASE_ADMIN_B (no CASE_A row, assigned in CASE_A)
const S_B = 'a2000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER
const SEARCH_CASE: Record<string, string> = { [S_A]: CASE_A, [S_OWN]: CASE_A, [S_B]: CASE_B };
const OWNER: Record<string, string> = { [S_A]: MEMBER, [S_OWN]: CASE_ADMIN_B, [S_B]: STRANGER };
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };
const REFUSED = { msg: -1, value: 'You are not permitted to delete this saved search' };

function build(opts: { noGate?: boolean } = {}) {
  const world = caseObjectWorld({ savedSearch: SEARCH_CASE });
  let failOwner = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL) {
      if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
      const [user, ids] = params as [string, string[]];
      return { success: true, data: ids.filter((id) => SEARCH_CASE[id]).map((id) => ({ nRefid: id, nCaseid: SEARCH_CASE[id], bOwnerAssigned: OWNER[id] === user && (ASSIGNED[user] ?? []).includes(SEARCH_CASE[id]) })) };
    }
    return world.rowQuery(sql, params);
  });
  const executeRef = jest.fn(async () => ({ success: true, data: [[{ msg: 1, value: 'Deleted' }]] }));
  const db = { rowQuery, executeRef };
  const service = new BundleCreationService(db as any, {} as any, {} as any, {} as any, {} as any, opts.noGate ? undefined : (world.gate as any));
  const del = (user: string, nSearchid: string, extra: Record<string, unknown> = {}) => service.deleteSavedSearch({ nSearchid, nMasterid: user, ...extra } as any);
  const deletes = () => executeRef.mock.calls.filter(([name]: any[]) => name === 'savedsearch_delete');
  return { world, rowQuery, del, deletes, failOwnerNext: () => { failOwner = true; } };
}

describe('DELETE /bundles/saved-search: the saved search\'s case team before et_savedsearch_delete (Task 26, C1 writes)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  beforeEach(() => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  it('an owner who is an active member deletes as before, after the access limit', async () => {
    const b = build();
    await expect(b.del(MEMBER, S_A)).resolves.toEqual({ msg: 1, value: 'Deleted' });
    expect(b.deletes()).toHaveLength(1);
    expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.savedSearch, [MEMBER, [S_A]]);
    expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it.each([['removed from (or never on) the case', STRANGER], ['with an inactive team row', INACTIVE]])('a caller %s is refused with 403; no SP', async (_why, user) => {
    const b = build();
    await expect(b.del(user, S_A)).rejects.toMatchObject({ status: 403, response: REFUSED });
    expect(b.deletes()).toEqual([]);
  });

  it('the owner assigned to a session of the case (no team row) deletes, after the access limit', async () => {
    const b = build();
    await b.del(CASE_ADMIN_B, S_OWN);
    expect(b.deletes()).toHaveLength(1);
    expect(b.rowQuery).toHaveBeenCalledWith(SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, [S_OWN]]);
    expect(b.world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it('an assignment-only caller who is NOT the owner is refused; no SP', async () => {
    const b = build();
    await expect(b.del(CASE_ADMIN_B, S_A)).rejects.toMatchObject({ status: 403 });
    expect(b.deletes()).toEqual([]);
  });

  it('a platform admin passes the team rule (the SP\'s owner rule still decides), the access limit not asked', async () => {
    const b = build();
    await b.del(ADMIN, S_B);
    expect(b.deletes()).toHaveLength(1);
    expect(b.world.gate.check).not.toHaveBeenCalled();
  });

  it('an ended member gets 403 case_access_ended with the switch on (no SP), and reaches the SP with it off', async () => {
    const b = build();
    await expect(b.del(ENDED, S_A)).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
    expect(b.deletes()).toEqual([]);
    process.env.CASE_ACCESS_ENFORCE = 'false';
    await b.del(ENDED, S_A);
    expect(b.deletes()).toHaveLength(1);
  });

  it('a failed case or owner look-up deletes nothing (500); a missing gate fails closed (503); a bad id is refused without a look-up', async () => {
    const b = build();
    b.world.failNext();
    await expect(b.del(MEMBER, S_A)).rejects.toMatchObject({ status: 500 });
    b.failOwnerNext();
    await expect(b.del(CASE_ADMIN_B, S_OWN)).rejects.toMatchObject({ status: 500 });
    b.rowQuery.mockClear();
    await expect(b.del(MEMBER, 'x')).rejects.toMatchObject({ status: 403 });
    expect(b.rowQuery).not.toHaveBeenCalled();
    expect(b.deletes()).toEqual([]);
    const n = build({ noGate: true });
    await expect(n.del(MEMBER, S_A)).rejects.toMatchObject({ status: 503 });
    expect(n.deletes()).toEqual([]);
  });
});
