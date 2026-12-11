import { ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL, DOCLINK_OWNER_SESSION_ASSIGNED_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { ADMIN, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '../testing/case-object-world';
import { CASE_OBJECT_CHECK_FAILED } from './case-object-change-gate';
import { assertCanReadFactAsTeam, assertOwnFactBySessionAssignment, isCaseObjectRefusal, teamReadableDocLinkIds } from './case-object-team-read';

/*
 * Task 20 fix round 3 (B2; owner 2026-12-05 "Yes, same rule"): the "team only" rule of the remaining FACT / DocLink
 * detail reads, one place for coreapi and realtime-server. After the route's own view rule the caller passes when
 * ANY of: platform admin; ACTIVE member of the object's case (CASE_OBJECTS_ACCESS_SQL, resolved on the server); the
 * object's OWNER (read on the server) who is assigned to a session of that case (fix round 2's own-FACT exception,
 * assertOwnFactBySessionAssignment moved here unchanged; for a DocLink the same text over DocMaster). The access
 * limit of the case runs in every branch. The stand-in answers the owner texts from OWNER / ASSIGNED below.
 */

const F_A = 'f0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER
const F_A_OWN_STRANGER = 'f0000000-0000-4000-8000-0000000000a2'; // CASE_A, owner STRANGER (no CASE_A row, assigned in CASE_A)
const F_A_OWN_INACTIVE = 'f0000000-0000-4000-8000-0000000000a3'; // CASE_A, owner INACTIVE (row switched off, not assigned)
const F_B_OWN_MEMBER = 'f0000000-0000-4000-8000-0000000000b1'; // CASE_B, owner MEMBER (no CASE_B row, not assigned there)
const F_NONE = 'f0000000-0000-4000-8000-0000000000e1'; // no case
const D_A = 'd0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER
const D_A_OWN_STRANGER = 'd0000000-0000-4000-8000-0000000000a2'; // CASE_A, owner STRANGER (assigned in CASE_A)
const D_A2 = 'd0000000-0000-4000-8000-0000000000a3'; // CASE_A, owner MEMBER
const D_B = 'd0000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER
const D_UNKNOWN = 'd0000000-0000-4000-8000-0000000000ff';
const REFUSED = 'You are not permitted to view this fact';

const FACT_CASE: Record<string, string | null> = {
  [F_A]: CASE_A, [F_A_OWN_STRANGER]: CASE_A, [F_A_OWN_INACTIVE]: CASE_A, [F_B_OWN_MEMBER]: CASE_B, [F_NONE]: null,
};
const DOC_CASE: Record<string, string | null> = { [D_A]: CASE_A, [D_A_OWN_STRANGER]: CASE_A, [D_A2]: CASE_A, [D_B]: CASE_B };
const OWNER: Record<string, string> = {
  [F_A]: MEMBER, [F_A_OWN_STRANGER]: STRANGER, [F_A_OWN_INACTIVE]: INACTIVE, [F_B_OWN_MEMBER]: MEMBER, [F_NONE]: MEMBER,
  [D_A]: MEMBER, [D_A_OWN_STRANGER]: STRANGER, [D_A2]: MEMBER, [D_B]: STRANGER,
};
/** The cases each person holds an RSessionDetail row in (a non-deleted session of that case). ADMIN: none. */
const ASSIGNED: Record<string, string[]> = { [STRANGER]: [CASE_A], [ENDED]: [CASE_A] };
/** public.et_case_access_ended(user, case). */
const ENDED_IN: Record<string, string> = { [ENDED]: CASE_A };

const ownerAssigned = (user: string, id: string, nCaseid: string) =>
  OWNER[id] === user && (ASSIGNED[user] ?? []).includes(nCaseid) && ENDED_IN[user] !== nCaseid;

function build() {
  const world = caseObjectWorld({ fact: FACT_CASE, docLink: DOC_CASE });
  let failOwner = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL || sql === DOCLINK_OWNER_SESSION_ASSIGNED_SQL) {
      if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
      if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
        const [user, nFSid] = params;
        const nCaseid = FACT_CASE[nFSid];
        return { success: true, data: nCaseid ? [{ nCaseid, bOwnerAssigned: ownerAssigned(user, nFSid, nCaseid) }] : [] };
      }
      const [user, ids] = params as [string, string[]];
      return {
        success: true,
        data: ids.filter((id) => DOC_CASE[id]).map((id) => ({ nRefid: id, nCaseid: DOC_CASE[id], bOwnerAssigned: ownerAssigned(user, id, DOC_CASE[id]!) })),
      };
    }
    return world.rowQuery(sql, params);
  });
  const db = { rowQuery };
  const ownerCalls = (sql: string) => rowQuery.mock.calls.filter(([text]) => text === sql).map(([, p]) => p);
  return { world, db, rowQuery, ownerCalls, failOwnerNext: () => { failOwner = true; } };
}

const refusal = new ForbiddenException({ msg: -1, value: REFUSED });

describe('case-object team read (Task 20 fix round 3, B2)', () => {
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

  describe('assertCanReadFactAsTeam (one FACT)', () => {
    const read = (b: ReturnType<typeof build>, userId: unknown, nFSid: unknown) =>
      assertCanReadFactAsTeam(b.world.gate, b.db, userId, nFSid, REFUSED);

    it('serves an active member of the FACT\'s case after the access limit of that case; the owner text is not asked', async () => {
      const b = build();
      await expect(read(b, MEMBER, F_A)).resolves.toBeUndefined();
      expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [MEMBER, [F_A]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
      expect(b.ownerCalls(FACT_OWNER_SESSION_ASSIGNED_SQL)).toEqual([]);
    });

    it('serves a platform admin on no team, the access limit and the owner text not asked', async () => {
      const b = build();
      await expect(read(b, ADMIN, F_A)).resolves.toBeUndefined();
      expect(b.world.gate.check).not.toHaveBeenCalled();
      expect(b.ownerCalls(FACT_OWNER_SESSION_ASSIGNED_SQL)).toEqual([]);
    });

    it('serves the OWNER assigned to a session of the FACT\'s case (no team row there), after the access limit of that case', async () => {
      const b = build();
      await expect(read(b, STRANGER, F_A_OWN_STRANGER)).resolves.toBeUndefined();
      expect(b.ownerCalls(FACT_OWNER_SESSION_ASSIGNED_SQL)).toEqual([[STRANGER, F_A_OWN_STRANGER]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: STRANGER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses an assignment-only NON-owner (the FACT is not theirs), a never-member, an inactive row and an unassigned owner', async () => {
      for (const [user, id] of [
        [STRANGER, F_A], // assigned in CASE_A, not the owner
        [MEMBER, F_B_OWN_MEMBER], // owner, never on CASE_B's team, not assigned there
        [INACTIVE, F_A], // inactive row, not the owner
        [INACTIVE, F_A_OWN_INACTIVE], // inactive row, owner, not assigned
      ]) {
        const b = build();
        await expect(read(b, user, id)).rejects.toEqual(refusal);
        expect(b.ownerCalls(FACT_OWNER_SESSION_ASSIGNED_SQL)).toEqual([[user, id]]);
        expect(b.world.gate.check).not.toHaveBeenCalled();
      }
    });

    it('an ended member gets the access-limit 403 (not the route refusal, not the owner text)', async () => {
      const b = build();
      await expect(read(b, ENDED, F_A)).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended', nCaseid: CASE_A } });
      expect(b.ownerCalls(FACT_OWNER_SESSION_ASSIGNED_SQL)).toEqual([]);
    });

    it('refuses a FACT with no case and a caller or FACT that is not an id (no look-up for the ids)', async () => {
      const b = build();
      await expect(read(b, MEMBER, F_NONE)).rejects.toEqual(refusal);
      for (const [user, id] of [[undefined, F_A], ['x', F_A], [MEMBER, 'x'], [MEMBER, undefined]]) {
        const c = build();
        await expect(read(c, user, id)).rejects.toEqual(refusal);
        expect(c.rowQuery).not.toHaveBeenCalled();
      }
    });

    it('a failed case look-up or owner look-up is the fixed 500, never the database text', async () => {
      const b = build();
      b.world.failNext();
      await expect(read(b, MEMBER, F_A)).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
      const c = build();
      c.failOwnerNext();
      await expect(read(c, STRANGER, F_A_OWN_STRANGER)).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
      expect(c.world.gate.check).not.toHaveBeenCalled();
    });

    it('assertOwnFactBySessionAssignment is the fix round 2 helper, unchanged: yes = the limit, no = the refusal', async () => {
      const b = build();
      await expect(assertOwnFactBySessionAssignment(b.db, b.world.gate, STRANGER, F_A_OWN_STRANGER, REFUSED)).resolves.toBeUndefined();
      await expect(assertOwnFactBySessionAssignment(b.db, b.world.gate, STRANGER, F_A, REFUSED)).rejects.toEqual(refusal);
      expect(isCaseObjectRefusal(refusal, REFUSED)).toBe(true);
      expect(isCaseObjectRefusal(new ForbiddenException({ msg: -1, value: 'other' }), REFUSED)).toBe(false);
      expect(isCaseObjectRefusal(new InternalServerErrorException({ msg: -1, value: REFUSED }), REFUSED)).toBe(false);
    });
  });

  describe('teamReadableDocLinkIds (DocLinks, each id on its own)', () => {
    const keep = (b: ReturnType<typeof build>, userId: unknown, ids: string[]) => teamReadableDocLinkIds(b.world.gate, b.db, userId, ids);

    it('keeps the DocLinks of cases the caller is an active member of, in the order asked; the owner text only for the rest', async () => {
      const b = build();
      await expect(keep(b, MEMBER, [D_B, D_A2, D_A, D_UNKNOWN])).resolves.toEqual([D_A2, D_A]);
      expect(b.ownerCalls(DOCLINK_OWNER_SESSION_ASSIGNED_SQL)).toEqual([[MEMBER, [D_B, D_UNKNOWN]]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('keeps the DocLinks an assignment-only person OWNS in the assigned case, after its access limit; drops the ones they do not own', async () => {
      const b = build();
      await expect(keep(b, STRANGER, [D_A, D_A_OWN_STRANGER])).resolves.toEqual([D_A_OWN_STRANGER]);
      expect(b.ownerCalls(DOCLINK_OWNER_SESSION_ASSIGNED_SQL)).toEqual([[STRANGER, [D_A, D_A_OWN_STRANGER]]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: STRANGER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('drops everything for an inactive row and a never-member; nothing asked of the owner text when nothing is left to ask', async () => {
      const b = build();
      await expect(keep(b, INACTIVE, [D_A, D_A2])).resolves.toEqual([]);
      expect(b.world.gate.check).not.toHaveBeenCalled();
      const c = build();
      await expect(keep(c, MEMBER, ['x'])).resolves.toEqual([]);
      expect(c.rowQuery).not.toHaveBeenCalled();
    });

    it('keeps every DocLink with a case for a platform admin; the access limit not asked', async () => {
      const b = build();
      await expect(keep(b, ADMIN, [D_A, D_B])).resolves.toEqual([D_A, D_B]);
      expect(b.world.gate.check).not.toHaveBeenCalled();
      expect(b.ownerCalls(DOCLINK_OWNER_SESSION_ASSIGNED_SQL)).toEqual([]);
    });

    it('an ended member gets the access-limit 403; lower-case, de-duplicated ids', async () => {
      const b = build();
      await expect(keep(b, ENDED, [D_A])).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended' } });
      const c = build();
      await expect(keep(c, MEMBER, [D_A.toUpperCase(), D_A])).resolves.toEqual([D_A]);
    });

    it('a failed case or owner look-up is the fixed 500', async () => {
      const b = build();
      b.world.failNext();
      await expect(keep(b, MEMBER, [D_A])).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
      const c = build();
      c.failOwnerNext();
      await expect(keep(c, STRANGER, [D_A_OWN_STRANGER])).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
    });
  });
});

/*
 * Task 30 fix round 1 (C1, controller ruling 2026-12-06): an inactive row is treated exactly like no row. The gate
 * now answers `revoked` for an inactive person even when they are session-assigned, so the own-work helpers take that
 * answer as "no team row" (the own-work text decides, as for a removed person). Equal outcomes are asserted.
 */
describe('own work of an inactive, session-assigned owner = own work of a removed, session-assigned owner (Task 30 fix round 1, C1)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  const D_A_OWN_INACTIVE = 'd0000000-0000-4000-8000-0000000000a4';
  beforeEach(() => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    ASSIGNED[INACTIVE] = [CASE_A];
    DOC_CASE[D_A_OWN_INACTIVE] = CASE_A;
    OWNER[D_A_OWN_INACTIVE] = INACTIVE;
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    delete ASSIGNED[INACTIVE];
    delete DOC_CASE[D_A_OWN_INACTIVE];
    delete OWNER[D_A_OWN_INACTIVE];
    jest.restoreAllMocks();
  });
  /** The gate as the new batch SQL answers it: INACTIVE has a CASE_A row and none active, so revoked there. */
  const withRevokedGate = (b: ReturnType<typeof build>) => {
    b.world.gate.check.mockImplementation(async (caller: any, sources: any[]) =>
      (caller?.userId === INACTIVE && sources.some((s) => s?.nCaseid === CASE_A) ? { kind: 'revoked', nCaseid: CASE_A } : { kind: 'pass' }));
    return b;
  };
  const settle = (p: Promise<unknown>) => p.then((value) => ({ ok: true, value }), (e: any) => ({ ok: false, status: e?.getStatus?.(), body: e?.getResponse?.() }));

  it('own FACT: served to the inactive assigned owner exactly as to the removed assigned owner', async () => {
    const inactive = await settle(assertCanReadFactAsTeam(withRevokedGate(build()).world.gate, withRevokedGate(build()).db, INACTIVE, F_A_OWN_INACTIVE, REFUSED));
    const b = withRevokedGate(build());
    const inactiveSame = await settle(assertCanReadFactAsTeam(b.world.gate, b.db, INACTIVE, F_A_OWN_INACTIVE, REFUSED));
    const r = build();
    const removed = await settle(assertCanReadFactAsTeam(r.world.gate, r.db, STRANGER, F_A_OWN_STRANGER, REFUSED));
    expect(inactiveSame).toEqual(removed);
    expect(inactive).toEqual(removed);
    expect(removed).toEqual({ ok: true, value: undefined });
  });

  it('own DocLink: kept for the inactive assigned owner exactly as for the removed assigned owner', async () => {
    const b = withRevokedGate(build());
    const inactive = await teamReadableDocLinkIds(b.world.gate, b.db, INACTIVE, [D_A_OWN_INACTIVE, D_A]);
    const r = build();
    const removed = await teamReadableDocLinkIds(r.world.gate, r.db, STRANGER, [D_A_OWN_STRANGER, D_A]);
    expect(inactive).toEqual([D_A_OWN_INACTIVE]);
    expect(removed).toEqual([D_A_OWN_STRANGER]);
  });

  it('a FACT the inactive person does not own is still refused (only own work survives)', async () => {
    const b = withRevokedGate(build());
    await expect(assertCanReadFactAsTeam(b.world.gate, b.db, INACTIVE, F_A, REFUSED)).rejects.toEqual(refusal);
  });

  it('an active member is unchanged: served through membership, the gate asked as before', async () => {
    const b = build();
    await expect(assertCanReadFactAsTeam(b.world.gate, b.db, MEMBER, F_A, REFUSED)).resolves.toBeUndefined();
    expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });
});
