import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';
import {
  PAGINATION_ACCESS_SQL,
  PaginationCaseAdminMiddleware,
  assertPaginationAccess,
} from './pagination-access';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const SECTION = '22222222-2222-4222-8222-222222222222';
const BUNDLE = '33333333-3333-4333-8333-333333333333';
const FILE = '44444444-4444-4444-8444-444444444444';
const TASK = '55555555-5555-4555-8555-555555555555';

/** A DbService stand-in answering the one look-up with `row`. */
function dbWith(row: Record<string, unknown> | null, success = true) {
  return { rowQuery: jest.fn().mockResolvedValue({ success, data: row ? [row] : [] }) };
}

function row(over: Record<string, unknown> = {}) {
  return {
    nCaseCase: null, nSectionCase: null, nBundleCase: null, nFileCase: null, nTaskCase: null,
    aCases: [CASE_A], bAdmin: false, bCaseAdmin: true, ...over,
  };
}

describe('assertPaginationAccess (P-2: Case Admin of the one case every id is in)', () => {
  it('lets a Case Admin of the section\'s case through and returns that case', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A }));
    await expect(assertPaginationAccess(db, USER, { nSectionid: SECTION })).resolves.toEqual({ nCaseid: CASE_A, bAdmin: false });
    expect(db.rowQuery).toHaveBeenCalledWith(PAGINATION_ACCESS_SQL, [USER, null, SECTION, null, null, null, CASE_ADMIN_ROLE_ID]);
  });

  it('refuses a signed-in user who is not Case Admin of that case (403)', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A, bCaseAdmin: false }));
    await expect(assertPaginationAccess(db, USER, { nSectionid: SECTION })).rejects.toBeInstanceOf(ForbiddenException);
  });

  it('lets an active global admin through without a Case Admin row', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A, bAdmin: true, bCaseAdmin: false }));
    await expect(assertPaginationAccess(db, USER, { nSectionid: SECTION })).resolves.toEqual({ nCaseid: CASE_A, bAdmin: true });
  });

  it('refuses ids from two different cases (admin of A naming a file of B)', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A, nFileCase: CASE_B, aCases: [CASE_A, CASE_B] }));
    await expect(assertPaginationAccess(db, USER, { nSectionid: SECTION, nBundledetailid: FILE }))
      .rejects.toBeInstanceOf(ForbiddenException);
  });

  it('refuses an id that is not found (no case)', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A, nBundleCase: null }));
    await expect(assertPaginationAccess(db, USER, { nSectionid: SECTION, nBundleid: BUNDLE }))
      .rejects.toBeInstanceOf(ForbiddenException);
  });

  it('checks nCaseid and nSectionid together (non-paginated run)', async () => {
    const db = dbWith(row({ nCaseCase: CASE_A, nSectionCase: CASE_B, aCases: [CASE_A, CASE_B] }));
    await expect(assertPaginationAccess(db, USER, { nCaseid: CASE_A, nSectionid: SECTION }))
      .rejects.toBeInstanceOf(ForbiddenException);
  });

  it('resolves the case of a pagination task for stop', async () => {
    const db = dbWith(row({ nTaskCase: CASE_A }));
    await expect(assertPaginationAccess(db, USER, { nPtaskid: TASK })).resolves.toEqual({ nCaseid: CASE_A, bAdmin: false });
    expect(db.rowQuery).toHaveBeenCalledWith(PAGINATION_ACCESS_SQL, [USER, null, null, null, null, TASK, CASE_ADMIN_ROLE_ID]);
  });

  it('400 when no id is named at all, without querying', async () => {
    const db = dbWith(row());
    await expect(assertPaginationAccess(db, USER, {})).rejects.toBeInstanceOf(BadRequestException);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('400 when an id is not a uuid', async () => {
    const db = dbWith(row());
    await expect(assertPaginationAccess(db, USER, { nSectionid: "x' or 1=1" })).rejects.toBeInstanceOf(BadRequestException);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('treats null, empty and the nil uuid as "not named"', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A }));
    await assertPaginationAccess(db, USER, {
      nSectionid: SECTION, nBundleid: '', nBundledetailid: null, nPtaskid: '00000000-0000-0000-0000-000000000000',
    });
    expect(db.rowQuery).toHaveBeenCalledWith(PAGINATION_ACCESS_SQL, [USER, null, SECTION, null, null, null, CASE_ADMIN_ROLE_ID]);
  });

  it('403 when the caller id is missing (no token user)', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A }));
    await expect(assertPaginationAccess(db, undefined, { nSectionid: SECTION })).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('fails closed (500) when the look-up fails', async () => {
    const db = dbWith(null, false);
    await expect(assertPaginationAccess(db, USER, { nSectionid: SECTION })).rejects.toBeInstanceOf(InternalServerErrorException);
  });

  it('fails closed (500) when the query throws', async () => {
    const db = { rowQuery: jest.fn().mockRejectedValue(new Error('down')) };
    await expect(assertPaginationAccess(db, USER, { nSectionid: SECTION })).rejects.toBeInstanceOf(InternalServerErrorException);
  });
});

describe('PaginationCaseAdminMiddleware', () => {
  function res() {
    const r: any = {};
    r.status = jest.fn().mockReturnValue(r);
    r.json = jest.fn().mockReturnValue(r);
    return r;
  }

  it('calls next() for a Case Admin, reading ids from the body and the token user', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A }));
    const mw = new PaginationCaseAdminMiddleware(db as any);
    const next = jest.fn();
    const r = res();
    await mw.use({ method: 'POST', body: { nSectionid: SECTION, nMasterid: USER } } as any, r, next);
    expect(next).toHaveBeenCalledTimes(1);
    expect(r.status).not.toHaveBeenCalled();
  });

  it('answers 403 and does not call next() for a non-admin', async () => {
    const db = dbWith(row({ nSectionCase: CASE_A, bCaseAdmin: false }));
    const mw = new PaginationCaseAdminMiddleware(db as any);
    const next = jest.fn();
    const r = res();
    await mw.use({ method: 'POST', body: { nSectionid: SECTION, nMasterid: USER } } as any, r, next);
    expect(next).not.toHaveBeenCalled();
    expect(r.status).toHaveBeenCalledWith(403);
  });

  it('answers 400 for a bad id and 500 when the check cannot run', async () => {
    const next = jest.fn();
    const bad = res();
    await new PaginationCaseAdminMiddleware(dbWith(row()) as any)
      .use({ method: 'POST', body: { nPtaskid: 'nope', nMasterid: USER } } as any, bad, next);
    expect(bad.status).toHaveBeenCalledWith(400);

    const down = res();
    await new PaginationCaseAdminMiddleware(dbWith(null, false) as any)
      .use({ method: 'POST', body: { nPtaskid: TASK, nMasterid: USER } } as any, down, next);
    expect(down.status).toHaveBeenCalledWith(500);
    expect(next).not.toHaveBeenCalled();
  });
});

describe('PAGINATION_ACCESS_SQL', () => {
  it('resolves every id kind and checks an active Case Admin row and an active global admin', () => {
    expect(PAGINATION_ACCESS_SQL).toContain('"SectionMaster"');
    expect(PAGINATION_ACCESS_SQL).toContain('"BundleMaster"');
    expect(PAGINATION_ACCESS_SQL).toContain('"BundleDetail"');
    expect(PAGINATION_ACCESS_SQL).toContain('"Paginationtask"');
    expect(PAGINATION_ACCESS_SQL).toMatch(/"nRoleid" = \$7::uuid/);
    expect(PAGINATION_ACCESS_SQL).toMatch(/"isAdmin" = true AND u\."cStatus" = 'A'/);
  });
});
