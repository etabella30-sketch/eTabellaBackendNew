import { caseAccessAssignmentRouteOf } from '@app/permissions';
import { PermissionController } from './permission.controller';
import { PermissionService, PERMISSIONLIST_ACTIVE_ROW_SQL } from '../../services/permission/permission/permission.service';

/*
 * Task 30 fix round 2 (N3, controller ruling 2026-12-06, option a): GET permission/permissionlist is on the assignment
 * allow-list so the live-session page of an inactive + assigned person does not bounce to /dashboard; a caller with no
 * ACTIVE team row (and not a platform admin) gets exactly what a removed person gets: the same answer with
 * jPermission null (live, U3 on C1: 200 { msg: 1, jPermission: null, jEnforced: [] }). Never their role's modules.
 */
const CASE = '20000000-0000-4000-8000-000000000001';
const ACTIVE = '10000000-0000-4000-8000-000000000001';
const INACTIVE = '10000000-0000-4000-8000-000000000002'; // rows in the case, none active; UserPermission rows remain
const REMOVED = '10000000-0000-4000-8000-000000000003'; // no row, no UserPermission rows
const ADMIN = '10000000-0000-4000-8000-000000000004';
const ENFORCED = ['RT'];

function build(opts: { lookupFails?: boolean } = {}) {
  const db = {
    // et_pm_get_user_permission as it answers today: the caller's UserPermission modules (kept for an inactive person).
    executeRef: jest.fn(async (_fn: string, q: any) => ({
      success: true,
      data: [[{ msg: 1, jPermission: q.nMasterid === REMOVED ? null : ['PT', 'RT'], jEnforced: ENFORCED }]],
    })),
    rowQuery: jest.fn(async (text: string, params: any[]) => {
      if (opts.lookupFails) return { success: false, error: 'down' };
      if (text !== PERMISSIONLIST_ACTIVE_ROW_SQL) throw new Error('unexpected query');
      return { success: true, data: params[1] === ACTIVE ? [{ '?column?': 1 }] : [] };
    }),
  };
  const svc = new PermissionService(db as any, {} as any);
  const ctrl = new PermissionController(svc);
  const call = (userId: string, isAdmin = false) =>
    ctrl.getUserpermissionList({ nCaseid: CASE, nMasterid: userId } as any, { etCaller: { userId, isPlatformAdmin: isAdmin } } as any, isAdmin);
  return { db, call };
}

describe('permission/permissionlist for a caller with no active team row (Task 30 fix round 2, N3)', () => {
  it('is on the assignment allow-list', () => {
    expect(caseAccessAssignmentRouteOf(PermissionController.prototype.getUserpermissionList)).toMatch(/removed-person answer/);
  });

  it('inactive and removed get the identical answer: jPermission null, everything else as the route answers', async () => {
    const { call } = build();
    const inactive = await call(INACTIVE);
    const removed = await call(REMOVED);
    expect(removed).toEqual({ msg: 1, jPermission: null, jEnforced: ENFORCED });
    expect(inactive).toEqual(removed);
  });

  it('an active member and a platform admin are unchanged (the admin without a look-up)', async () => {
    const member = build();
    expect(await member.call(ACTIVE)).toEqual({ msg: 1, jPermission: ['PT', 'RT'], jEnforced: ENFORCED });
    const admin = build();
    expect(await admin.call(ADMIN, true)).toEqual({ msg: 1, jPermission: ['PT', 'RT'], jEnforced: ENFORCED });
    expect(admin.db.rowQuery).not.toHaveBeenCalled();
  });

  it('a failed look-up gives the removed-person answer (fails closed)', async () => {
    const { call } = build({ lookupFails: true });
    expect(await call(ACTIVE)).toEqual({ msg: 1, jPermission: null, jEnforced: ENFORCED });
  });

  it('the look-up is an ACTIVE-row test on the asked case for the verified caller', () => {
    expect(PERMISSIONLIST_ACTIVE_ROW_SQL.replace(/\s+/g, ' ')).toBe(
      `SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2 AND t."cStatus" = 'A' LIMIT 1`);
  });
});
