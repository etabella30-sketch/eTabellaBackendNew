import { Logger } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL, QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL, QUICK_MARKS_EXISTING_SQL } from '@app/permissions';
import { ADMIN, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '@app/global/testing/case-object-world';
import { FactService } from './fact.service';
import { IssueService } from '../issue/issue.service';

/*
 * Task 26 (C1 writes, audit §3.2): realtime-server's quick-mark deletes, fact/deleteHighlights (also the venue-box relay
 * row fact.quickmark.delete, sent with the person's edge token), DELETE issue/deleteHighlights (the same FactService
 * path) and issue/removemultihighlights, delete a quick mark for its owner (or a platform admin) in any case, so an
 * owner who had left the case's team, whose row was switched off or who was ended still deleted it. Now Task 20 fix
 * round 3 B2's rule runs first (all or nothing): a platform admin, an ACTIVE member of the mark's case, or its owner
 * assigned to a session of that case (QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL); then the access limit; then the owner
 * rule and the SP as before. A refusal is the owner rule's own 403 words; nothing is deleted.
 */

const H_A = 'a3000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER
const H_A2 = 'a3000000-0000-4000-8000-0000000000a3'; // CASE_A, owner MEMBER
const H_OWN = 'a3000000-0000-4000-8000-0000000000a2'; // CASE_A, owner CASE_ADMIN_B (no CASE_A row, assigned in CASE_A)
const H_B = 'a3000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER
const H_NOCASE = 'a3000000-0000-4000-8000-0000000000c1'; // no case (legacy), owner MEMBER
const H_E = 'a3000000-0000-4000-8000-0000000000a4'; // CASE_A, owner ENDED
const H_R = 'a3000000-0000-4000-8000-0000000000a5'; // CASE_A, owner STRANGER (removed from / never on CASE_A's team)
const H_GONE = 'a3000000-0000-4000-8000-0000000000d1'; // no RHighlights row (already deleted)
const MARK_CASE: Record<string, string | null> = { [H_A]: CASE_A, [H_A2]: CASE_A, [H_OWN]: CASE_A, [H_B]: CASE_B, [H_NOCASE]: null, [H_E]: CASE_A, [H_R]: CASE_A };
const OWNER: Record<string, string> = { [H_A]: MEMBER, [H_A2]: MEMBER, [H_OWN]: CASE_ADMIN_B, [H_B]: STRANGER, [H_NOCASE]: MEMBER, [H_E]: ENDED, [H_R]: STRANGER };
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };
const REFUSED = 'You can only delete your own quick marks';
/** The SPs' reply the routes pass on unchanged (res.data[0]). */
const SP_REPLY = [{ msg: 1, value: 'Deleted' }];

function build() {
  const world = caseObjectWorld({ quickMark: MARK_CASE });
  let failOwnWork = false;
  let failExisting = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    // Fix round 1 (I-1): which marks still exist (a missing row has nothing to protect).
    if (sql === QUICK_MARKS_EXISTING_SQL) {
      if (failExisting) { failExisting = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
      return { success: true, data: (params[0] as string[]).filter((id) => id in MARK_CASE).map((id) => ({ nHid: id })) };
    }
    if (sql === QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL) {
      if (failOwnWork) { failOwnWork = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
      const [user, ids] = params as [string, string[]];
      return { success: true, data: ids.filter((id) => MARK_CASE[id]).map((id) => ({ nRefid: id, nCaseid: MARK_CASE[id], bOwnerAssigned: OWNER[id] === user && (ASSIGNED[user] ?? []).includes(MARK_CASE[id]!) })) };
    }
    if (sql.includes('"QfactLegacyConversion"')) return { success: true, data: [] };
    if (sql.includes('"RHighlights"') && !sql.includes('unnest')) return { success: true, data: params[0] in OWNER ? [{ nUserid: OWNER[params[0]] }] : [] }; // the owner rule
    return world.rowQuery(sql, params);
  });
  const executeRef = jest.fn(async () => ({ success: true, data: [[{ msg: 1, value: 'Deleted' }]] }));
  const db = { rowQuery, executeRef };
  const facts = new FactService(db as any, {} as any, undefined, undefined, undefined, world.gate as any);
  const issues = new IssueService(db as any, {} as any, facts);
  const one = (user: string, nHid: string, isAdmin = user === ADMIN) => facts.deleteHighlights({ nHid, nMasterid: user } as any, 'D', isAdmin);
  const viaIssue = (user: string, nHid: string) => issues.deleteHighlights({ nHid }, 'D', { userId: user, isAdmin: user === ADMIN } as any);
  const many = (user: string, jHids: string[]) => issues.removemultihighlights({ jHids, nUserid: user } as any, { userId: user, isAdmin: user === ADMIN } as any);
  const writes = () => executeRef.mock.calls.map(([name]: any[]) => name);
  return { world, rowQuery, executeRef, one, viaIssue, many, writes, failOwnWorkNext: () => { failOwnWork = true; }, failExistingNext: () => { failExisting = true; } };
}

describe('realtime-server quick-mark deletes: the case team before the owner rule (Task 26, C1 writes)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  beforeEach(() => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  describe.each([
    ['fact/deleteHighlights', 'one'],
    ['issue/deleteHighlights', 'viaIssue'],
  ] as const)('%s', (_route, how) => {
    it('an owner who is an active member deletes, after the access limit', async () => {
      const b = build();
      await (b as any)[how](MEMBER, H_A);
      expect(b.writes()).toEqual(['qmark_handler']);
      expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.quickMark, [MEMBER, [H_A]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('an owner removed from the case team / inactive is refused in the owner rule\'s words; nothing deleted', async () => {
      const b = build();
      await expect((b as any)[how](STRANGER, H_B)).resolves.toBeDefined(); // STRANGER owns H_B and is on CASE_B: allowed
      for (const [user, mark] of [[INACTIVE, H_A], [STRANGER, H_A]] as const) {
        await expect((b as any)[how](user, mark)).rejects.toMatchObject({ status: 403, message: REFUSED });
      }
      expect(b.writes()).toEqual(['qmark_handler']);
    });

    it('the owner assigned to a session of the case (no team row) deletes; an assignment-only non-owner is refused', async () => {
      const b = build();
      await (b as any)[how](CASE_ADMIN_B, H_OWN);
      expect(b.rowQuery).toHaveBeenCalledWith(QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, [H_OWN]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
      await expect((b as any)[how](CASE_ADMIN_B, H_A)).rejects.toMatchObject({ status: 403 });
      expect(b.writes()).toEqual(['qmark_handler']);
    });

    it('a platform admin deletes any mark, the access limit not asked', async () => {
      const b = build();
      await (b as any)[how](ADMIN, H_B);
      expect(b.writes()).toEqual(['qmark_handler']);
      expect(b.world.gate.check).not.toHaveBeenCalled();
    });

    it('an ended member gets 403 case_access_ended with the switch on (nothing deleted), and deletes with it off', async () => {
      const b = build();
      await expect((b as any)[how](ENDED, H_E)).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
      expect(b.writes()).toEqual([]);
      process.env.CASE_ACCESS_ENFORCE = 'false';
      await (b as any)[how](ENDED, H_E);
      expect(b.writes()).toEqual(['qmark_handler']);
    });

    it('a mark with no case (legacy) is refused for a non-admin', async () => {
      const b = build();
      await expect((b as any)[how](MEMBER, H_NOCASE)).rejects.toMatchObject({ status: 403 });
      expect(b.writes()).toEqual([]);
    });

    // Fix round 1 (review I-1, controller ruling 2026-12-06): a mark that no longer exists is a quiet success again (a
    // retry from a second device or a stale tab); nothing is protected and the SP deletes nothing for it.
    it('a mark that no longer exists is served as before Task 26 (no 403), for a member and for a stranger', async () => {
      const b = build();
      await expect((b as any)[how](MEMBER, H_GONE)).resolves.toEqual(SP_REPLY);
      await expect((b as any)[how](STRANGER, H_GONE)).resolves.toEqual(SP_REPLY);
      expect(b.writes()).toEqual(['qmark_handler', 'qmark_handler']);
      expect(b.rowQuery).not.toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.quickMark, expect.anything());
    });

    it('a failed existence look-up deletes nothing: the failure row', async () => {
      const b = build();
      b.failExistingNext();
      await expect((b as any)[how](MEMBER, H_A)).resolves.toMatchObject({ msg: -1 });
      expect(b.writes()).toEqual([]);
    });

    it('a failed case or owner look-up deletes nothing: the failure row', async () => {
      const b = build();
      b.world.failNext();
      await expect((b as any)[how](MEMBER, H_A)).resolves.toMatchObject({ msg: -1 });
      b.failOwnWorkNext();
      await expect((b as any)[how](CASE_ADMIN_B, H_OWN)).resolves.toMatchObject({ msg: -1 });
      expect(b.writes()).toEqual([]);
    });
  });

  describe('issue/removemultihighlights (all or nothing)', () => {
    it('an active member deletes their own marks, after the access limit', async () => {
      const b = build();
      await b.many(MEMBER, [H_A, H_A2]);
      expect(b.writes()).toEqual(['realtime_delete_multiple_rhighlights']);
      expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.quickMark, [MEMBER, [H_A, H_A2]]);
    });

    it('one mark of a case the caller is not on refuses the whole list before any SP', async () => {
      const b = build();
      await expect(b.many(STRANGER, [H_B, H_A])).rejects.toMatchObject({ status: 403, message: REFUSED });
      await expect(b.many(INACTIVE, [H_A])).rejects.toMatchObject({ status: 403 });
      expect(b.writes()).toEqual([]);
    });

    it('the session-assigned owner deletes; an ended member is refused 403; a failed look-up 500; nothing deleted on refusal', async () => {
      const b = build();
      await b.many(CASE_ADMIN_B, [H_OWN]);
      expect(b.writes()).toEqual(['realtime_delete_multiple_rhighlights']);
      await expect(b.many(ENDED, [H_E])).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
      b.world.failNext();
      await expect(b.many(MEMBER, [H_A])).rejects.toMatchObject({ status: 500 });
      expect(b.writes()).toEqual(['realtime_delete_multiple_rhighlights']);
    });

    // Fix round 1 (review I-1): ids with no row are left out of the team check; the rest is still all or nothing.
    it('only missing marks: served, the SP runs as before Task 26', async () => {
      const b = build();
      await expect(b.many(STRANGER, [H_GONE])).resolves.toEqual(SP_REPLY);
      expect(b.writes()).toEqual(['realtime_delete_multiple_rhighlights']);
    });

    it('a missing mark plus a member\'s own mark: served, the SP gets both ids', async () => {
      const b = build();
      await b.many(MEMBER, [H_GONE, H_A]);
      expect(b.executeRef).toHaveBeenCalledWith('realtime_delete_multiple_rhighlights', expect.objectContaining({ jHids: [H_GONE, H_A] }));
      expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.quickMark, [MEMBER, [H_A]]);
    });

    it('a missing mark plus an existing mark with no case (non-admin): refused before the SP', async () => {
      const b = build();
      await expect(b.many(MEMBER, [H_GONE, H_NOCASE])).rejects.toMatchObject({ status: 403, message: REFUSED });
      expect(b.writes()).toEqual([]);
    });

    it('a missing mark plus a removed person\'s own mark: refused before the SP', async () => {
      const b = build();
      await expect(b.many(STRANGER, [H_GONE, H_R])).rejects.toMatchObject({ status: 403, message: REFUSED });
      expect(b.writes()).toEqual([]);
    });

    it('a failed existence look-up: 500, nothing deleted', async () => {
      const b = build();
      b.failExistingNext();
      await expect(b.many(MEMBER, [H_GONE, H_A])).rejects.toMatchObject({ status: 500 });
      expect(b.writes()).toEqual([]);
    });

    it('a platform admin passes; an empty list deletes nothing and asks nothing', async () => {
      const b = build();
      await b.many(ADMIN, [H_A, H_B]);
      expect(b.world.gate.check).not.toHaveBeenCalled();
      b.rowQuery.mockClear();
      await b.many(MEMBER, []);
      expect(b.rowQuery).not.toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.quickMark, expect.anything());
    });
  });
});
