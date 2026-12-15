import { RequestMethod } from '@nestjs/common';
import { CASE_OF_REF_SQL } from '@app/permissions';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { CASE_KEY_DENIED, CASE_KEY_SQL, DOCS_SERVICE_KEYS, VIEW_CASE_KEY } from '@app/global/utility/module-permission/case-keys';
import { HYPERLINK_NOT_ONE_CASE, HyperlinkKeyMiddleware } from './hyperlink-key.middleware';
import { HyperlinkModule } from './hyperlink.module';
import { HyperlinkController } from './hyperlink.controller';

/**
 * Documents card S2 (plan 2026-12-11-documents-card, owner D4 (a)): starting a hyperlink job (auto, index, deep) needs,
 * for anyone but a super admin, an active Case Admin of the one case every id is in, with View case and Auto hyperlink
 * on. Today any member could start one. No 3.0 screen calls these routes yet.
 */
const CASE = '33333333-3333-4333-8333-333333333333';
const OTHER = '44444444-4444-4444-8444-444444444444';
const ME = '11111111-1111-4111-8111-111111111111';
const SEC = '5a5a5a5a-5a5a-4a5a-8a5a-5a5a5a5a5a5a';
const SEC_OTHER = '5d5d5d5d-5d5d-4d5d-8d5d-5d5d5d5d5d5d';

const world = { admin: true, off: new Set<string>(), down: false, keysDown: false };
const db: any = {
  rowQuery: jest.fn(async (sql: string, p: any[]): Promise<any> => {
    if (world.down) return { success: false };
    if (sql === CASE_OF_REF_SQL.section) return { success: true, data: p[0] === SEC ? [{ nCaseid: CASE }] : p[0] === SEC_OTHER ? [{ nCaseid: OTHER }] : [] };
    if (/"nRoleid" = \$3 and "cStatus"/.test(sql)) return { success: true, data: world.admin && p[0] === CASE ? [{ '?column?': 1 }] : [] };
    if (sql === CASE_KEY_SQL) return world.keysDown ? { success: false } : { success: true, data: [{ ok: !world.off.has(p[2]) }] };
    throw new Error(`unexpected SQL: ${sql}`);
  }),
};
function run(req: any) {
  const res: any = { statusCode: 200 };
  res.status = jest.fn((s: number) => { res.statusCode = s; return res; });
  res.json = jest.fn((b: unknown) => { res.body = b; return res; });
  const next = jest.fn();
  return Promise.resolve(new HyperlinkKeyMiddleware(db).use(req, res, next)).then(() => ({ res, next }));
}
const job = (more: object = {}, isAdmin = false) => ({ isAdmin, body: { nCaseid: CASE, nSectionid: SEC, cType: 'T', nMasterid: ME, ...more } });

beforeEach(() => {
  db.rowQuery.mockClear();
  Object.assign(world, { admin: true, down: false, keysDown: false });
  world.off.clear();
});

describe('HyperlinkKeyMiddleware', () => {
  it('a Case Admin of the case with View case and Auto hyperlink starts the job', async () => {
    expect((await run(job())).next).toHaveBeenCalled();
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_KEY_SQL, [CASE, ME, DOCS_SERVICE_KEYS.AUTO_HYPERLINK]);
  });

  it('without Auto hyperlink: 403 with the sentence and the key; without View case: refused for View case', async () => {
    world.off.add(DOCS_SERVICE_KEYS.AUTO_HYPERLINK);
    const { res, next } = await run(job());
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    const s = CASE_KEY_DENIED[DOCS_SERVICE_KEYS.AUTO_HYPERLINK];
    expect(res.body).toEqual({ msg: -1, value: s, message: s, cCode: 'permission_denied', cKey: DOCS_SERVICE_KEYS.AUTO_HYPERLINK });
    world.off.clear();
    world.off.add(VIEW_CASE_KEY);
    expect((await run(job())).res.body).toEqual(expect.objectContaining({ cKey: VIEW_CASE_KEY }));
  });

  it('a member who is not a Case Admin of the case is refused before any key is read', async () => {
    world.admin = false;
    const { res, next } = await run(job());
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual({ msg: -1, value: 'Case Admin rights required', message: 'Case Admin rights required' });
    expect(db.rowQuery.mock.calls.some(([sql]) => sql === CASE_KEY_SQL)).toBe(false);
  });

  it('a section of another case than nCaseid, or no case at all, is refused', async () => {
    for (const body of [job({ nSectionid: SEC_OTHER }), { isAdmin: false, body: { cType: 'T', nMasterid: ME } }]) {
      const { res, next } = await run(body);
      expect(next).not.toHaveBeenCalled();
      expect(res.statusCode).toBe(403);
      expect(res.body).toEqual({ msg: -1, value: HYPERLINK_NOT_ONE_CASE, message: HYPERLINK_NOT_ONE_CASE, cCode: 'permission_denied' });
    }
  });

  it('a database error refuses with 503 "Try again" (the case look-up and the key look-up)', async () => {
    world.down = true;
    const a = await run(job());
    expect(a.next).not.toHaveBeenCalled();
    expect(a.res.statusCode).toBe(503);
    expect(a.res.body).toEqual({ msg: -1, value: 'Try again' });
    world.down = false;
    world.keysDown = true;
    const b = await run(job());
    expect(b.next).not.toHaveBeenCalled();
    expect(b.res.statusCode).toBe(503);
  });

  it('a super admin starts any job without a check', async () => {
    world.down = true;
    expect((await run(job({ nSectionid: SEC_OTHER }, true))).next).toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
  });
});

describe('HyperlinkModule wiring', () => {
  const chains: { middleware: any[]; routes: any[] }[] = [];
  const consumer: any = {
    apply: (...middleware: any[]) => {
      const chain = { middleware, routes: [] as any[] };
      chains.push(chain);
      return { forRoutes: (...routes: any[]) => { chain.routes.push(...routes); return consumer; } };
    },
  };
  new HyperlinkModule().configure(consumer);

  it('authenticates the controller first, then checks the key on the job routes only (the list stays a read)', () => {
    expect(chains[0]).toEqual({ middleware: [JwtMiddleware], routes: [HyperlinkController] });
    expect(chains[1].middleware).toEqual([HyperlinkKeyMiddleware]);
    expect(chains[1].routes).toEqual(['starthyperlink', 'indexhyperlink', 'deephyperlink', 'autolink/start']
      .map((path) => ({ path, method: RequestMethod.POST })));
    expect(chains).toHaveLength(2);
  });
});
