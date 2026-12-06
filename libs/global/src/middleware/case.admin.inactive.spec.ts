import { CASE_ADMIN_SQL, caseAdminParams } from '@app/permissions';
import { CASE_ADMIN_ROLE_ID, CaseAdminMiddleware, isCaseAdmin } from './case.admin.middleware';

/*
 * Task 30 R1 (owner 2026-12-06, "Yes, block all"): an inactive TeamRelation row grants nothing, the Case Admin role
 * included. The fake below answers the middleware's own SQL text against TeamRelation rows the way Postgres would: a
 * row counts when case, user and role match and, if the text carries the active test, its cStatus is 'A'.
 */
const CASE = '11111111-1111-4111-8111-111111111111';
const OTHER_CASE = '11111111-1111-4111-8111-111111111112';
const USER = '33333333-3333-4333-8333-333333333333';

type Row = { nCaseid: string; nUserid: string; nRoleid: string; cStatus: string | null };

function world(rows: Row[]) {
  const rowQuery = jest.fn(async (sql: string, params: string[]) => {
    const active = /"cStatus"\s*=\s*'A'/.test(sql);
    const [nCaseid, nUserid, nRoleid] = params;
    const hit = rows.filter((r) => r.nCaseid === nCaseid && r.nUserid === nUserid && r.nRoleid === nRoleid
      && (!active || r.cStatus === 'A'));
    return { success: true, data: hit.map(() => ({ '?column?': 1 })) };
  });
  return { rowQuery };
}

const caseAdmin = (cStatus: string | null, nCaseid = CASE): Row => ({ nCaseid, nUserid: USER, nRoleid: CASE_ADMIN_ROLE_ID, cStatus });

async function run(rows: Row[], req: any) {
  const { rowQuery } = world(rows);
  const res: any = { status: jest.fn().mockReturnThis(), json: jest.fn().mockReturnThis() };
  const next = jest.fn();
  await new CaseAdminMiddleware({ rowQuery } as any).use(req, res, next);
  return { res, next, rowQuery };
}

describe('Case Admin rights need an ACTIVE row (Task 30 R1)', () => {
  const post = { method: 'POST', body: { nCaseid: CASE, nMasterid: USER } };

  it('an inactive Case Admin is refused the Case Admin routes (403, nothing runs)', async () => {
    for (const status of ['I', 'D', null]) {
      const { res, next } = await run([caseAdmin(status)], post);
      expect([status, res.status.mock.calls[0]?.[0]]).toEqual([status, 403]);
      expect(next).not.toHaveBeenCalled();
    }
  });

  it('reactivated, the same person is let through again', async () => {
    const { next } = await run([caseAdmin('A')], post);
    expect(next).toHaveBeenCalled();
  });

  it('an active Case Admin row elsewhere does not count for this case', async () => {
    const { res } = await run([caseAdmin('A', OTHER_CASE), caseAdmin('I')], post);
    expect(res.status).toHaveBeenCalledWith(403);
  });

  it('a platform admin is unchanged (no look-up)', async () => {
    const { next, rowQuery } = await run([caseAdmin('I')], { ...post, isAdmin: true });
    expect(next).toHaveBeenCalled();
    expect(rowQuery).not.toHaveBeenCalled();
  });

  it('isCaseAdmin and CASE_ADMIN_SQL read the same rule', async () => {
    const { rowQuery } = world([caseAdmin('I')]);
    await expect(isCaseAdmin({ rowQuery } as any, CASE, USER)).resolves.toBe(false);
    expect(CASE_ADMIN_SQL).toContain(`"cStatus" = 'A'`);
    const res = await rowQuery(CASE_ADMIN_SQL, [...caseAdminParams(CASE, USER)]);
    expect(res.data).toEqual([]);
  });
});
