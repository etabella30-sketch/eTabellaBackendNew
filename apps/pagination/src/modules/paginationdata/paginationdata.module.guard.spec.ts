import { RequestMethod } from '@nestjs/common';
import { CaseAdminMiddleware } from '@app/global/middleware/case.admin.middleware';
import { PaginationdataModule } from './paginationdata.module';
import { PaginationCaseAdminMiddleware } from '../../auth/pagination-access';

/** Records what configure() applies to which routes. */
function capture() {
  const applied: { mw: unknown[]; routes: unknown[] }[] = [];
  const consumer: any = {
    apply: (...mw: unknown[]) => ({
      forRoutes: (...routes: unknown[]) => { applied.push({ mw, routes }); return consumer; },
    }),
  };
  new PaginationdataModule().configure(consumer);
  return applied;
}

describe('PaginationdataModule guards (P-2)', () => {
  it('puts the Case Admin guard on every pagination write route', () => {
    const guarded = capture().find((a) => a.mw.includes(PaginationCaseAdminMiddleware));
    expect(guarded).toBeDefined();
    expect(guarded!.routes).toEqual(expect.arrayContaining([
      { path: 'paginationdata/pagination', method: RequestMethod.POST },
      { path: 'paginationdata/paginationNonPaginated', method: RequestMethod.POST },
      { path: 'paginationdata/paginationSection', method: RequestMethod.POST },
    ]));
  });

  it('leaves stoppagination to the own Task 21 rule of that route (one refusal shape, access limit, audit entry)', () => {
    const guarded = capture().find((a) => a.mw.includes(PaginationCaseAdminMiddleware));
    expect(guarded!.routes).not.toContainEqual({ path: 'paginationdata/stoppagination', method: RequestMethod.POST });
  });

  it('keeps the existing Case Admin check on getpagination', () => {
    const old = capture().find((a) => a.mw.includes(CaseAdminMiddleware));
    expect(old!.routes).toEqual([{ path: 'paginationdata/getpagination', method: RequestMethod.ALL }]);
  });
});
