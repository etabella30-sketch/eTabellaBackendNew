import { Logger } from '@nestjs/common';
import { Caller } from '@app/api-kernel';
import { PgRowQuery, PgSpExecutor } from '@app/platform-cloud';
import { CASE_OBJECTS_ACCESS_SQL, DOCLINK_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { DocLinkOperations, DocLinkWrites } from '@app/rt-features/doclink';
import { ADMIN, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '@app/global/testing/case-object-world';
import { CaseTeamDocLinkService } from './case-team-doclink.service';

/*
 * Task 26 (C1 writes, audit §3.2): realtime-server POST doclink/docdelete (also the venue-box relay row doclink.delete,
 * sent with the person's edge token) deleted a DocLink for its owner (DOCLINK_DELETE_ACCESS_SQL) in any case, so an
 * owner who had left the case's team, whose row was switched off or who was ended still deleted it. Now
 * CaseTeamDocLinkService.remove runs Task 20 fix round 3 B2's rule first (assertCanChangeCaseObjectsAsTeam: platform
 * admin, ACTIVE member of the DocLink's case, or its owner assigned to a session of that case) and the access limit,
 * then the owner gate and the SP (this app's DoclinkService, DOCLINK_WRITES). A refusal is the owner gate's own 403
 * words; nothing is written.
 */

const DL_A = 'b0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER
const DL_OWN = 'b0000000-0000-4000-8000-0000000000a2'; // CASE_A, owner CASE_ADMIN_B (no CASE_A row, assigned in CASE_A)
const DL_B = 'b0000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER
const DOC_CASE: Record<string, string> = { [DL_A]: CASE_A, [DL_OWN]: CASE_A, [DL_B]: CASE_B };
const OWNER: Record<string, string> = { [DL_A]: MEMBER, [DL_OWN]: CASE_ADMIN_B, [DL_B]: STRANGER };
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };
const REFUSED = 'You do not have a permission for delete';

const caller = (userId: string, family: Caller['family'] = 'cloud-jwt'): Caller =>
  ({ userId, family, isPlatformAdmin: userId === ADMIN, caseScope: family === 'edge-online' ? [CASE_A] : 'membership' });

function build() {
  const world = caseObjectWorld({ docLink: DOC_CASE });
  let failOwner = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === DOCLINK_OWNER_SESSION_ASSIGNED_SQL) {
      if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
      const [user, ids] = params as [string, string[]];
      return { success: true, data: ids.filter((id) => DOC_CASE[id]).map((id) => ({ nRefid: id, nCaseid: DOC_CASE[id], bOwnerAssigned: OWNER[id] === user && (ASSIGNED[user] ?? []).includes(DOC_CASE[id]) })) };
    }
    return world.rowQuery(sql, params);
  });
  const db = { rowQuery, executeRef: jest.fn() };
  const writes: DocLinkWrites = { insert: jest.fn(), remove: jest.fn(async () => [{ msg: 1, value: 'Deleted' }]) };
  const ops: DocLinkOperations = new CaseTeamDocLinkService(new PgSpExecutor(db as any), new PgRowQuery(db as any), writes, world.gate as any, { get: jest.fn(() => db) } as any);
  return { ops, world, rowQuery, writes, failOwnerNext: () => { failOwner = true; } };
}

describe('realtime-server POST doclink/docdelete: the case team before the owner gate (Task 26, C1 writes)', () => {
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

  it('an owner who is an active member deletes, after the access limit of the DocLink\'s case', async () => {
    const b = build();
    await expect(b.ops.remove(caller(MEMBER), { nDocid: DL_A } as any)).resolves.toEqual([{ msg: 1, value: 'Deleted' }]);
    expect(b.writes.remove).toHaveBeenCalledTimes(1);
    expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.docLink, [MEMBER, [DL_A]]);
    expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it.each([
    ['removed from (or never on) the case team', STRANGER, 'cloud-jwt'],
    ['whose team row is inactive', INACTIVE, 'cloud-jwt'],
    ['relayed by the venue box with an edge token', STRANGER, 'edge-online'],
  ] as const)('a caller %s is refused with the owner gate\'s 403 words; nothing is deleted', async (_why, user, family) => {
    const b = build();
    await expect(b.ops.remove(caller(user, family), { nDocid: DL_A } as any)).rejects.toMatchObject({ status: 403, message: REFUSED });
    expect(b.writes.remove).not.toHaveBeenCalled();
  });

  it('the owner assigned to a session of the case (no team row) deletes, after the access limit', async () => {
    const b = build();
    await b.ops.remove(caller(CASE_ADMIN_B), { nDocid: DL_OWN } as any);
    expect(b.writes.remove).toHaveBeenCalledTimes(1);
    expect(b.rowQuery).toHaveBeenCalledWith(DOCLINK_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, [DL_OWN]]);
    expect(b.world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it('an assignment-only caller who is NOT the owner is refused; nothing is deleted', async () => {
    const b = build();
    await expect(b.ops.remove(caller(CASE_ADMIN_B), { nDocid: DL_A } as any)).rejects.toMatchObject({ status: 403 });
    expect(b.writes.remove).not.toHaveBeenCalled();
  });

  it('a platform admin passes the team rule (the owner gate still decides), the access limit not asked', async () => {
    const b = build();
    await b.ops.remove(caller(ADMIN), { nDocid: DL_B } as any);
    expect(b.writes.remove).toHaveBeenCalledTimes(1);
    expect(b.world.gate.check).not.toHaveBeenCalled();
  });

  it('an ended member gets 403 case_access_ended with the switch on (nothing deleted), and reaches the owner gate with it off', async () => {
    const b = build();
    await expect(b.ops.remove(caller(ENDED), { nDocid: DL_A } as any)).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
    expect(b.writes.remove).not.toHaveBeenCalled();
    process.env.CASE_ACCESS_ENFORCE = 'false';
    await b.ops.remove(caller(ENDED), { nDocid: DL_A } as any);
    expect(b.writes.remove).toHaveBeenCalledTimes(1);
  });

  it('uses the verified caller, never the nMasterid the body carries', async () => {
    const b = build();
    await expect(b.ops.remove(caller(STRANGER), { nDocid: DL_A, nMasterid: MEMBER } as any)).rejects.toMatchObject({ status: 403 });
    expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.docLink, [STRANGER, [DL_A]]);
    expect(b.writes.remove).not.toHaveBeenCalled();
  });

  it('a failed case or owner look-up deletes nothing (500, fixed text); a missing id is refused without a look-up', async () => {
    const b = build();
    b.world.failNext();
    await expect(b.ops.remove(caller(MEMBER), { nDocid: DL_A } as any)).rejects.toMatchObject({ status: 500 });
    b.failOwnerNext();
    await expect(b.ops.remove(caller(CASE_ADMIN_B), { nDocid: DL_OWN } as any)).rejects.toMatchObject({ status: 500 });
    b.rowQuery.mockClear();
    await expect(b.ops.remove(caller(MEMBER), { nDocid: 'x' } as any)).rejects.toMatchObject({ status: 403 });
    expect(b.rowQuery).not.toHaveBeenCalled();
    expect(b.writes.remove).not.toHaveBeenCalled();
  });
});
