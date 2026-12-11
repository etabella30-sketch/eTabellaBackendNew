import 'reflect-metadata';
import * as fs from 'fs';
import * as path from 'path';
import { ForbiddenException } from '@nestjs/common';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { lastValueFrom, of } from 'rxjs';
import { collectRouteHandlers } from '@app/global/utility/http-surface/route-inventory';
import { CaseAccessInterceptor } from '@app/global/case-access';
import { caseAccessAssignmentRouteOf, caseAccessSessionRouteOf } from '@app/permissions';
import { PresentationModule } from 'apps/presentation/src/presentation.module';
import { PaginationModule } from 'apps/pagination/src/pagination.module';
import { HyperlinkModule } from 'apps/hyperlink/src/hyperlink.module';
import { SfuModule } from 'apps/sfu/src/sfu.module';

/*
 * Task 31 fix round 1 (review I5): presentation, pagination, hyperlink and sfu run CaseAccessInterceptor, so every
 * case-keyed route there refuses a person with no active team row in the case (verdict no_access, the revoked body),
 * switch ON and OFF. Ruling Q1 (binding): presentation viewers and sfu media joins with no team row lose access; none
 * of these routes is exempt and none takes a session assignment. This file pins that:
 *   - the 58 gated routes (direct / resolved in case-access-coverage.json), per app;
 *   - no uncovered route (Task 31 fix round 2, fix1-M6: present/remark/list and present/setup/getType are typed with an
 *     optional nCaseid and their handlers require a person on some team, code-table-access.ts; was a known gap of 2);
 *   - no gated handler carries @CaseAccessSessionRoute or @CaseAccessAssignmentRoute;
 *   - each app module provides the interceptor;
 *   - on each real handler, the interceptor refuses no_access (handler not run) and serves pass, switch ON and OFF.
 * The inventory with file:line and SPs: task-31-report.md, "Fix round 1", I5.
 */

const GATED: Record<string, string[]> = {
  presentation: [
    'DELETE /present/setup/clearSchedule', 'DELETE /present/setup/scheduleDelete',
    'GET /present/detail', 'GET /present/doc/position', 'GET /present/highlight/list', 'GET /present/individual/detail',
    'GET /present/nav/tabs', 'GET /present/online/users', 'GET /present/remark/list', 'GET /present/running/screenshare',
    'GET /present/setup/caseDetails', 'GET /present/setup/contactList', 'GET /present/setup/detail', 'GET /present/setup/files',
    'GET /present/setup/getType', 'GET /present/setup/getsetup', 'GET /present/setup/getsubType', 'GET /present/setup/homedetail', 'GET /present/setup/list',
    'GET /present/setup/ongoinglist', 'GET /present/setup/recentFiles', 'GET /present/setup/recentFilesIds',
    'GET /present/setup/scheduleList', 'GET /present/setup/teams/users',
    'GET /present/share/links/list', 'GET /present/share/links/sharedbypresenter', 'GET /present/tool/detail', 'GET /present/tool/users',
    'POST /present/end', 'POST /present/highlight/color/change', 'POST /present/highlight/delete', 'POST /present/highlight/save',
    'POST /present/highlight/unsave', 'POST /present/individual/joined', 'POST /present/individual/request/join',
    'POST /present/manage/docs', 'POST /present/remark/insert', 'POST /present/setup/files_serial_update',
    'POST /present/setup/insert', 'POST /present/setup/setsetup', 'POST /present/setup/update_status',
    'POST /present/share/links', 'POST /present/tool/manage/request', 'POST /present/tool/manage/status', 'POST /present/tool/manage/user',
  ],
  pagination: [
    'GET /paginationdata/getpagination', 'POST /paginationdata/pagination', 'POST /paginationdata/paginationNonPaginated', 'POST /paginationdata/paginationSection',
    'POST /paginationdata/stoppagination',
  ],
  hyperlink: ['GET /hyperlinks', 'POST /deephyperlink', 'POST /indexhyperlink', 'POST /starthyperlink'],
  sfu: ['POST /manage/connect-transport', 'POST /manage/consume', 'POST /manage/create-transport', 'POST /manage/join', 'POST /manage/produce'],
};
/** Case-keyed in practice but not seen by the interceptor (untyped query): served to anyone signed in. Owner decision. */
const UNCOVERED: Record<string, string[]> = {
  presentation: [],
  pagination: [], hyperlink: [], sfu: [],
};

const MODULES: Record<string, unknown> = { presentation: PresentationModule, pagination: PaginationModule, hyperlink: HyperlinkModule, sfu: SfuModule };
const coverage = JSON.parse(fs.readFileSync(path.join(__dirname, 'case-access-coverage.json'), 'utf8')) as Record<string, Record<string, string>>;
const sorted = (a: string[]) => [...a].sort();

function handlers(app: string): { route: string; fn: Function }[] {
  return collectRouteHandlers(MODULES[app]).map(({ route, controller, handler }) => ({
    route, fn: (controller as any).prototype[handler as unknown as string] as Function,
  }));
}

const U = '10000000-0000-4000-8000-000000000001';
const C = '20000000-0000-4000-8000-000000000001';
function run(verdict: unknown, enforced: boolean, route: string, fn: Function) {
  const gate = { check: jest.fn(async () => verdict) };
  const handle = jest.fn(() => of('ok'));
  const [method, p] = route.split(' ');
  const req = { route: { path: p }, method, query: { nCaseid: C }, body: { nCaseid: C }, etCaller: { userId: U, family: 'cloud-jwt', isPlatformAdmin: false } };
  const ctx: any = { getType: () => 'http', switchToHttp: () => ({ getRequest: () => req }), getHandler: () => fn };
  const result = lastValueFrom(new CaseAccessInterceptor(gate as any, { enforced: () => enforced }).intercept(ctx, { handle } as any));
  return { gate, handle, result };
}

describe('case access: presentation, pagination, hyperlink, sfu (Task 31 fix round 1, I5)', () => {
  for (const app of Object.keys(GATED)) {
    describe(app, () => {
      it('the gated routes are exactly the pinned list (direct / resolved in the committed coverage)', () => {
        const gated = Object.entries(coverage[app]).filter(([, c]) => c === 'direct' || c === 'resolved').map(([r]) => r);
        expect(sorted(gated)).toEqual(sorted(GATED[app]));
      });

      it('the uncovered routes are exactly the pinned known gap', () => {
        const unc = Object.entries(coverage[app]).filter(([, c]) => c === 'uncovered').map(([r]) => r);
        expect(sorted(unc)).toEqual(sorted(UNCOVERED[app]));
      });

      it('no gated handler is exempted from no_access (no session scope, no assignment allow-list)', () => {
        const marked = handlers(app)
          .filter(({ route }) => GATED[app].includes(route))
          .filter(({ fn }) => caseAccessSessionRouteOf(fn) !== null || caseAccessAssignmentRouteOf(fn) !== null)
          .map(({ route }) => route);
        expect(marked).toEqual([]);
      });

      it('the module provides CaseAccessInterceptor', () => {
        const providers: any[] = Reflect.getMetadata('providers', MODULES[app]) ?? [];
        expect(providers.filter((p) => p?.provide === APP_INTERCEPTOR).map((p) => p.useClass)).toContain(CaseAccessInterceptor);
      });

      it('every gated handler: no_access is refused (403, handler not run) and a member is served, switch ON and OFF', async () => {
        const rows = handlers(app).filter(({ route }) => GATED[app].includes(route));
        expect(rows.length).toBeGreaterThanOrEqual(GATED[app].length);
        for (const { route, fn } of rows) {
          for (const enforced of [true, false]) {
            const refused = run({ kind: 'no_access', nCaseid: C }, enforced, route, fn);
            const err: any = await refused.result.catch((e) => e);
            expect({ route, enforced, forbidden: err instanceof ForbiddenException, cCode: err?.getResponse?.()?.cCode }).toEqual({ route, enforced, forbidden: true, cCode: 'case_access_revoked' });
            expect(refused.handle).not.toHaveBeenCalled();
            expect((refused.gate.check.mock.calls[0] as any[])[2]).toEqual(enforced ? { noAccess: true } : { noAccess: true, limit: false });

            const served = run({ kind: 'pass' }, enforced, route, fn);
            expect({ route, enforced, result: await served.result }).toEqual({ route, enforced, result: 'ok' });
          }
        }
      });
    });
  }
});
