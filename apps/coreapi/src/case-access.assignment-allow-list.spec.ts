import { Logger } from '@nestjs/common';
import { lastValueFrom, of } from 'rxjs';
import { CaseAccessInterceptor } from '@app/global/case-access';
import { caseAccessAssignmentRouteOf } from '@app/permissions';
import { CaseController } from './controllers/case/case.controller';
import { BundlesController } from './controllers/bundle/bundles.controller';
import { CommonController } from './controllers/common/common.controller';
import { TeamDataController } from './controllers/team/team-data.controller';
import { FactController } from './controllers/fact/fact.controller';
import { NavigationController } from './controllers/navigation/navigation.controller';
import { AssignController } from './controllers/assign/assign.controller';
import { WeblinkController } from './controllers/weblink/weblink.controller';

/*
 * Task 30 fix round 1 (C1, controller ruling 2026-12-06): an inactive team row is treated exactly like no row. The gate
 * answers `revoked` for an inactive person whether or not they hold a session assignment in the case; only the routes
 * on the assignment allow-list (@CaseAccessAssignmentRoute) let that answer through to the route's own rule, which is
 * what a removed (no row) person gets. Each case below runs the real interceptor over the real coreapi handler.
 *   inactive + assigned = gate `revoked`; removed + assigned = gate `pass` (no row); active + assigned = gate `pass`.
 */
const U = '10000000-0000-4000-8000-000000000001';
const C = '20000000-0000-4000-8000-000000000001';
const REVOKED_BODY = { message: 'You do not have access to this case.', cCode: 'case_access_revoked', nCaseid: C };

async function through(handler: Function, verdict: any, enforced: boolean) {
  const gate = { check: jest.fn(async () => verdict) };
  const req = { route: { path: '/x' }, query: { nCaseid: C }, body: {}, etCaller: { userId: U, family: 'cloud-jwt', isPlatformAdmin: false } };
  const ctx: any = { getType: () => 'http', switchToHttp: () => ({ getRequest: () => req }), getHandler: () => handler };
  const handle = jest.fn(() => of('served'));
  const out = await lastValueFrom(new CaseAccessInterceptor(gate as any, { enforced: () => enforced }).intercept(ctx, { handle } as any))
    .then((value) => ({ served: true, value }), (e: any) => ({ served: false, status: e?.getStatus?.(), body: e?.getResponse?.() }));
  return { ...out, handlerRan: handle.mock.calls.length === 1 };
}

const INACTIVE_ASSIGNED = { kind: 'revoked', nCaseid: C };
const REMOVED_ASSIGNED = { kind: 'pass' };
const ACTIVE_ASSIGNED = { kind: 'pass' };

const REFUSED: Array<[string, Function]> = [
  ['case home (case/casedetail)', CaseController.prototype.getCaseDetail],
  ['caseinfo (case/caseinfo)', CaseController.prototype.getCaseinfo],
  ['documents (bundles/filedata)', BundlesController.prototype.getFiledata],
  ['bundles (bundles/sections)', BundlesController.prototype.getSections],
  ['issues (common/getissuelist)', CommonController.prototype.getIssuelist],
  ['team users (team-data/userlist)', TeamDataController.prototype.getUsers],
];

const OWN_WORK: Array<[string, Function]> = [
  ['fact/factdetail', FactController.prototype.getFactdetail],
  ['fact/factissuelinks', FactController.prototype.getFactIssuelinks],
  ['fact/factcontact', FactController.prototype.getFactContact],
  ['fact/facttask', FactController.prototype.getFacttask],
  ['fact/factlinks', FactController.prototype.getFactlinks],
  ['fact/factshared', FactController.prototype.getFactshared],
  ['navigation/sharedusers', NavigationController.prototype.sharedusers],
  ['assign/viewTask', AssignController.prototype.viewTask],
  ['weblink/deleteweb', WeblinkController.prototype.deleteWeb],
];

describe('coreapi: the assignment allow-list (Task 30 fix round 1, C1)', () => {
  beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
  afterAll(() => jest.restoreAllMocks());

  for (const enforced of [true, false]) {
    describe(`switch ${enforced ? 'on' : 'off'}`, () => {
      it.each(REFUSED)('inactive + assigned is refused on %s (403 revoked, the handler never runs)', async (_name, handler) => {
        expect(caseAccessAssignmentRouteOf(handler)).toBeNull();
        expect(await through(handler, INACTIVE_ASSIGNED, enforced)).toEqual({ served: false, status: 403, body: REVOKED_BODY, handlerRan: false });
      });

      it.each(REFUSED)('active + assigned is unchanged on %s (served)', async (_name, handler) => {
        expect(await through(handler, ACTIVE_ASSIGNED, enforced)).toEqual({ served: true, value: 'served', handlerRan: true });
      });

      it.each(OWN_WORK)('own work on %s: inactive + assigned gets exactly what removed + assigned gets (the route\'s own rule)', async (_name, handler) => {
        expect(caseAccessAssignmentRouteOf(handler)).toMatch(/own-work/);
        const inactive = await through(handler, INACTIVE_ASSIGNED, enforced);
        const removed = await through(handler, REMOVED_ASSIGNED, enforced);
        expect(inactive).toEqual(removed);
        expect(inactive).toEqual({ served: true, value: 'served', handlerRan: true });
      });
    });
  }
});
