import { ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL, QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { ADMIN, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '../testing/case-object-world';
import { CASE_OBJECT_CHECK_FAILED } from './case-object-change-gate';
import { assertCanChangeCaseObjectsAsTeam, FACT_OWN_WORK, teamCaseObjectIds } from './case-object-team-read';

/*
 * Task 26 (controller ruling 2026-12-06): the remaining C1 routes take Task 20 fix round 3 B2's rule for reads AND
 * writes, through one helper over any CASE_OBJECTS_ACCESS_SQL kind and the kind's own-work text: platform admin; an
 * ACTIVE member of the object's case; or the object's owner assigned to a session of that case (the own-work text
 * decides both); then the access limit of every case kept. teamCaseObjectIds drops what fails (reads);
 * assertCanChangeCaseObjectsAsTeam refuses the whole request unless every id passes (writes, before any SP).
 */

const Q_A = 'a0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER
const Q_A_OWN_STRANGER = 'a0000000-0000-4000-8000-0000000000a2'; // CASE_A, owner STRANGER (assigned in CASE_A)
const Q_A_OWN_INACTIVE = 'a0000000-0000-4000-8000-0000000000a3'; // CASE_A, owner INACTIVE (not assigned)
const Q_B = 'a0000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER (member there)
const Q_NONE = 'a0000000-0000-4000-8000-0000000000e1'; // no case, owner MEMBER
const Q_UNKNOWN = 'a0000000-0000-4000-8000-0000000000ff';
const F_A_OWN_STRANGER = 'f0000000-0000-4000-8000-0000000000a2';
const REFUSED = 'You can only delete your own quick marks';

const QM_CASE: Record<string, string | null> = { [Q_A]: CASE_A, [Q_A_OWN_STRANGER]: CASE_A, [Q_A_OWN_INACTIVE]: CASE_A, [Q_B]: CASE_B, [Q_NONE]: null };
const FACT_CASE: Record<string, string | null> = { [F_A_OWN_STRANGER]: CASE_A };
const OWNER: Record<string, string> = {
  [Q_A]: MEMBER, [Q_A_OWN_STRANGER]: STRANGER, [Q_A_OWN_INACTIVE]: INACTIVE, [Q_B]: STRANGER, [Q_NONE]: MEMBER, [F_A_OWN_STRANGER]: STRANGER,
};
const ASSIGNED: Record<string, string[]> = { [STRANGER]: [CASE_A], [ENDED]: [CASE_A] };
const ENDED_IN: Record<string, string> = { [ENDED]: CASE_A };
const ownerAssigned = (user: string, id: string, nCaseid: string) =>
  OWNER[id] === user && (ASSIGNED[user] ?? []).includes(nCaseid) && ENDED_IN[user] !== nCaseid;

function build() {
  const world = caseObjectWorld({ quickMark: QM_CASE, fact: FACT_CASE });
  let failOwner = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL || sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
      if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
      if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
        const [user, id] = params;
        const nCaseid = FACT_CASE[id];
        return { success: true, data: nCaseid ? [{ nCaseid, bOwnerAssigned: ownerAssigned(user, id, nCaseid) }] : [] };
      }
      const [user, ids] = params as [string, string[]];
      return { success: true, data: ids.filter((id) => QM_CASE[id]).map((id) => ({ nRefid: id, nCaseid: QM_CASE[id], bOwnerAssigned: ownerAssigned(user, id, QM_CASE[id]!) })) };
    }
    return world.rowQuery(sql, params);
  });
  const owner = () => rowQuery.mock.calls.filter(([t]) => t === QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL).map(([, p]) => p);
  return { world, db: { rowQuery }, rowQuery, owner, failOwnerNext: () => { failOwner = true; } };
}

const read = (b: ReturnType<typeof build>, userId: unknown, ids: unknown[]) =>
  teamCaseObjectIds(b.world.gate, b.db, 'quickMark', userId, ids, QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL);
const change = (b: ReturnType<typeof build>, userId: unknown, ids: unknown[]) =>
  assertCanChangeCaseObjectsAsTeam(b.world.gate, b.db, 'quickMark', userId, ids, QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL, REFUSED);
const refusal = new ForbiddenException({ msg: -1, value: REFUSED });

describe('case-object team rule for any kind (Task 26)', () => {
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

  describe('teamCaseObjectIds (reads: drop what fails)', () => {
    it('keeps an active member\'s objects after the access limit of their case; the own-work text is not asked', async () => {
      const b = build();
      await expect(read(b, MEMBER, [Q_A])).resolves.toEqual({ kept: [Q_A], ownWork: [] });
      expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.quickMark, [MEMBER, [Q_A]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
      expect(b.owner()).toEqual([]);
    });

    it('keeps everything for a platform admin, no limit asked, no own-work text', async () => {
      const b = build();
      await expect(read(b, ADMIN, [Q_A, Q_B, Q_NONE])).resolves.toEqual({ kept: [Q_A, Q_B, Q_NONE], ownWork: [] });
      expect(b.world.gate.check).not.toHaveBeenCalled();
      expect(b.owner()).toEqual([]);
    });

    it('keeps the session-assigned OWNER\'s object (no team row in its case) and marks it own work, after the limit', async () => {
      const b = build();
      await expect(read(b, STRANGER, [Q_A_OWN_STRANGER, Q_B])).resolves.toEqual({ kept: [Q_A_OWN_STRANGER, Q_B], ownWork: [Q_A_OWN_STRANGER] });
      expect(b.owner()).toEqual([[STRANGER, [Q_A_OWN_STRANGER]]]);
      const cases = b.world.gate.check.mock.calls.flatMap(([, s]) => s.map((x: any) => x.nCaseid)).sort();
      expect(cases).toEqual([CASE_A, CASE_B].sort());
    });

    it('drops an assigned NON-owner, a never-member, an inactive row, an unassigned owner, unknown and caseless ids', async () => {
      const b = build();
      await expect(read(b, STRANGER, [Q_A])).resolves.toEqual({ kept: [], ownWork: [] }); // assigned in A, not the owner
      await expect(read(b, MEMBER, [Q_B])).resolves.toEqual({ kept: [], ownWork: [] }); // never on B's team
      await expect(read(b, INACTIVE, [Q_A, Q_A_OWN_INACTIVE])).resolves.toEqual({ kept: [], ownWork: [] });
      await expect(read(b, MEMBER, [Q_UNKNOWN, Q_NONE])).resolves.toEqual({ kept: [], ownWork: [] });
      expect(b.world.gate.check).not.toHaveBeenCalled();
    });

    it('takes the token user only: no look-up for a non-uuid caller or no ids', async () => {
      const b = build();
      await expect(read(b, undefined, [Q_A])).resolves.toEqual({ kept: [], ownWork: [] });
      await expect(read(b, MEMBER, ['x', null])).resolves.toEqual({ kept: [], ownWork: [] });
      expect(b.rowQuery).not.toHaveBeenCalled();
    });

    it('lets the access limit refuse an ended member while CASE_ACCESS_ENFORCE is on, and serves them while it is off', async () => {
      const b = build();
      // ENDED holds an active CASE_A row whose access ended: a member for the team rule, then the limit.
      await expect(read(b, ENDED, [Q_A])).rejects.toMatchObject({ status: 403 });
      process.env.CASE_ACCESS_ENFORCE = 'false';
      await expect(read(build(), ENDED, [Q_A])).resolves.toEqual({ kept: [Q_A], ownWork: [] });
    });

    it('answers a failed look-up (case or own-work) with the fixed 500, no database text', async () => {
      const b = build();
      b.world.failNext();
      await expect(read(b, MEMBER, [Q_A])).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
      const c = build();
      c.failOwnerNext();
      await expect(read(c, STRANGER, [Q_A_OWN_STRANGER])).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
      expect(c.world.gate.check).not.toHaveBeenCalled();
    });

    it('reads a FACT\'s own work one FACT at a time with the existing FACT text (FACT_OWN_WORK)', async () => {
      const b = build();
      await expect(teamCaseObjectIds(b.world.gate, b.db, 'fact', STRANGER, [F_A_OWN_STRANGER], FACT_OWN_WORK))
        .resolves.toEqual({ kept: [F_A_OWN_STRANGER], ownWork: [F_A_OWN_STRANGER] });
      expect(b.rowQuery).toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [STRANGER, F_A_OWN_STRANGER]);
    });
  });

  describe('assertCanChangeCaseObjectsAsTeam (writes: all or nothing)', () => {
    it('passes an active member, a platform admin, and the session-assigned owner (after the limit)', async () => {
      await expect(change(build(), MEMBER, [Q_A])).resolves.toEqual({ kept: [Q_A], ownWork: [] });
      await expect(change(build(), ADMIN, [Q_B])).resolves.toEqual({ kept: [Q_B], ownWork: [] });
      const b = build();
      await expect(change(b, STRANGER, [Q_A_OWN_STRANGER])).resolves.toEqual({ kept: [Q_A_OWN_STRANGER], ownWork: [Q_A_OWN_STRANGER] });
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: STRANGER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses the whole request when one id fails, before any limit call', async () => {
      for (const [user, ids] of [
        [MEMBER, [Q_A, Q_B]], // one foreign id
        [STRANGER, [Q_A]], // assigned, not the owner
        [INACTIVE, [Q_A_OWN_INACTIVE]], // inactive row, owner, not assigned
        [MEMBER, [Q_NONE]], // caseless
        [MEMBER, [Q_UNKNOWN]],
        [undefined, [Q_A]],
        [MEMBER, []],
        [MEMBER, ['not-a-uuid']],
      ] as Array<[unknown, unknown[]]>) {
        const b = build();
        await expect(change(b, user, ids)).rejects.toEqual(refusal);
        expect(b.world.gate.check).not.toHaveBeenCalled();
      }
    });

    it('refuses an ended member with the access limit\'s 403 while the switch is on, passes them while it is off', async () => {
      await expect(change(build(), ENDED, [Q_A])).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
      process.env.CASE_ACCESS_ENFORCE = '';
      await expect(change(build(), ENDED, [Q_A])).resolves.toEqual({ kept: [Q_A], ownWork: [] });
    });

    it('a failed look-up is the fixed 500', async () => {
      const b = build();
      b.world.failNext();
      await expect(change(b, MEMBER, [Q_A])).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
    });
  });
});

describe('own work of an inactive, session-assigned owner (Task 30 fix round 1, C1): the same as a removed, assigned owner', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  beforeEach(() => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    ASSIGNED[INACTIVE] = [CASE_A];
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    delete ASSIGNED[INACTIVE];
    jest.restoreAllMocks();
  });
  const revokedGate = (b: ReturnType<typeof build>) => {
    b.world.gate.check.mockImplementation(async (caller: any) =>
      (caller?.userId === INACTIVE ? { kind: 'revoked', nCaseid: CASE_A } : { kind: 'pass' }));
    return b;
  };

  it('reads: the own quick mark is kept, with the own-work flag, as for the removed owner', async () => {
    const inactive = await read(revokedGate(build()), INACTIVE, [Q_A_OWN_INACTIVE, Q_A]);
    const removed = await read(build(), STRANGER, [Q_A_OWN_STRANGER, Q_A]);
    expect(inactive).toEqual({ kept: [Q_A_OWN_INACTIVE], ownWork: [Q_A_OWN_INACTIVE] });
    expect(removed).toEqual({ kept: [Q_A_OWN_STRANGER], ownWork: [Q_A_OWN_STRANGER] });
  });

  it('writes: the own quick mark may be changed, as for the removed owner; another\'s is refused', async () => {
    await expect(change(revokedGate(build()), INACTIVE, [Q_A_OWN_INACTIVE])).resolves.toEqual({ kept: [Q_A_OWN_INACTIVE], ownWork: [Q_A_OWN_INACTIVE] });
    await expect(change(build(), STRANGER, [Q_A_OWN_STRANGER])).resolves.toEqual({ kept: [Q_A_OWN_STRANGER], ownWork: [Q_A_OWN_STRANGER] });
    await expect(change(revokedGate(build()), INACTIVE, [Q_A])).rejects.toEqual(refusal);
  });
});
