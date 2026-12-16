import { CASE_OF_REF_SQL } from '@app/permissions';
import {
  DOCS, DOCS_DENIED, DOCS_NOT_CHECKED, DOCS_NOT_ONE_CASE, SECTION_NAME_MAX, SECTION_REFUSAL, SECTION_TYPE_SQL,
  DocsSectionMiddleware,
} from './documents-card.middleware';

/**
 * Sections made by a case admin (owner 2026-12-16, "as recommended"): `bundles-creations/sectionbuilder` was super
 * admin only (H1 2026-12-11) and no screen called it. Now a super admin, or an active case admin of the case with View
 * case and Create folder ('N') or Rename ('E'), may make or rename a shared section of the case; only a generic section
 * ('M') or a Core Bundle ('CO'), never a Master Bundle, Transcripts or a person's own section. Delete ('D', a hard
 * delete) stays super admin only. The name is trimmed, not blank and fits the column.
 */
const CASE = '33333333-3333-4333-8333-333333333333';
const OTHER_CASE = '44444444-4444-4444-8444-444444444444';
const ME = '11111111-1111-4111-8111-111111111111';
const SEC_MB = '5a5a5a5a-5a5a-4a5a-8a5a-5a5a5a5a5a5a';
const SEC_GEN = '5b5b5b5b-5b5b-4b5b-8b5b-5b5b5b5b5b5b';
const SEC_CORE = '5c5c5c5c-5c5c-4c5c-8c5c-5c5c5c5c5c5c';
const SEC_MINE = '5d5d5d5d-5d5d-4d5d-8d5d-5d5d5d5d5d5d';
const SEC_OTHER = '5e5e5e5e-5e5e-4e5e-8e5e-5e5e5e5e5e5e';
const VIEW = 'case.view_case';

const SECTIONS: Record<string, { nCaseid: string; nUserid: string | null; cFoldertype: string }> = {
  [SEC_MB]: { nCaseid: CASE, nUserid: null, cFoldertype: 'MB' },
  [SEC_GEN]: { nCaseid: CASE, nUserid: null, cFoldertype: 'M' },
  [SEC_CORE]: { nCaseid: CASE, nUserid: null, cFoldertype: 'CO' },
  [SEC_MINE]: { nCaseid: CASE, nUserid: ME, cFoldertype: 'CF' },
  [SEC_OTHER]: { nCaseid: OTHER_CASE, nUserid: null, cFoldertype: 'M' },
};

interface World { adminOf: string[]; keys: string[]; down?: boolean }
let world: World;
const ok = (data: unknown[]) => ({ success: true, data });
const stub = {
  rowQuery: jest.fn(async (sql: string, params: any[] = []): Promise<any> => {
    if (world.down) return { success: false, error: 'down' };
    const id = String(params[0]);
    if (/et_my_case_allows/.test(sql)) return ok([{ ok: world.keys.includes(String(params[2])) }]);
    if (/"nRoleid" = \$3 and "cStatus"/.test(sql)) return ok(world.adminOf.includes(id) ? [{ '?column?': 1 }] : []);
    if (sql === CASE_OF_REF_SQL.section) return ok(SECTIONS[id] ? [{ nCaseid: SECTIONS[id].nCaseid }] : []);
    if (sql === SECTION_TYPE_SQL) return ok(SECTIONS[id] ? [{ nSectionid: id, ...SECTIONS[id] }] : []);
    throw new Error(`unexpected SQL: ${sql}`);
  }),
};
const db = stub as any;

function run(req: any) {
  const res: any = { statusCode: 200, body: undefined as unknown };
  res.status = jest.fn((s: number) => { res.statusCode = s; return res; });
  res.json = jest.fn((b: unknown) => { res.body = b; return res; });
  const next = jest.fn();
  return Promise.resolve(new DocsSectionMiddleware(db).use(req, res, next)).then(() => ({ res, next }));
}
const ALL = [VIEW, ...Object.values(DOCS)];
const setWorld = (more: Partial<World> = {}) => { world = { adminOf: [CASE], keys: ALL, ...more }; };
const create = (more: object = {}, isAdmin = false) =>
  ({ isAdmin, body: { nMasterid: ME, nCaseid: CASE, cFolder: 'Core Bundle 2', cFoldertype: 'CO', permission: 'N', ...more } });
const rename = (more: object = {}, isAdmin = false) =>
  ({ isAdmin, body: { nMasterid: ME, nCaseid: CASE, nSectionid: SEC_GEN, cFolder: 'Expert reports', cFoldertype: 'M', permission: 'E', ...more } });
const denied = (key: string) => ({ message: DOCS_DENIED[key], cCode: 'permission_denied', cKey: key });
const refused = (message: string) => ({ message, cCode: 'permission_denied' });

beforeEach(() => { stub.rowQuery.mockClear(); setWorld(); });

describe('sectionbuilder: create a section (N)', () => {
  it.each(['M', 'CO'])('a case admin with View case and Create folder makes a %s section', async (type) => {
    const { res, next } = await run(create({ cFoldertype: type }));
    expect(res.status).not.toHaveBeenCalled();
    expect(next).toHaveBeenCalledTimes(1);
  });

  it('a super admin makes one without a key check', async () => {
    setWorld({ adminOf: [], keys: [] });
    const { next } = await run(create({}, true));
    expect(next).toHaveBeenCalledTimes(1);
  });

  it.each(['MB', 'TS', 'CB', 'CF', 'TF', '', undefined])('type %p is refused, a super admin too', async (type) => {
    for (const isAdmin of [false, true]) {
      const { res, next } = await run(create({ cFoldertype: type }, isAdmin));
      expect(res.statusCode).toBe(403);
      expect(res.body).toEqual(refused(SECTION_REFUSAL.TYPE));
      expect(next).not.toHaveBeenCalled();
    }
  });

  it('without Create folder: refused with the key', async () => {
    setWorld({ keys: [VIEW] });
    const { res, next } = await run(create());
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(denied(DOCS.CREATE_FOLDER));
    expect(next).not.toHaveBeenCalled();
  });

  it('without View case: refused with that key', async () => {
    setWorld({ keys: [DOCS.CREATE_FOLDER] });
    const { res } = await run(create());
    expect(res.body).toEqual(denied(VIEW));
  });

  it('not a case admin of the case: refused', async () => {
    setWorld({ adminOf: [OTHER_CASE] });
    const { res, next } = await run(create());
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual({ message: 'Case Admin rights required' });
    expect(next).not.toHaveBeenCalled();
  });

  it('no case named: refused', async () => {
    const { res, next } = await run(create({ nCaseid: undefined }));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(refused(DOCS_NOT_ONE_CASE));
    expect(next).not.toHaveBeenCalled();
  });

  it('a section of another case named with it: refused', async () => {
    const { res } = await run(create({ nSectionid: SEC_OTHER }));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(refused(DOCS_NOT_ONE_CASE));
  });

  it.each([['blank', '   '], ['missing', undefined], ['not text', 12], ['too long', 'x'.repeat(SECTION_NAME_MAX + 1)]])(
    'a %s name is refused, a super admin too', async (_why, name) => {
      for (const isAdmin of [false, true]) {
        const { res, next } = await run(create({ cFolder: name }, isAdmin));
        expect(res.statusCode).toBe(403);
        expect(res.body).toEqual(refused(SECTION_REFUSAL.NAME));
        expect(next).not.toHaveBeenCalled();
      }
    });

  it('the name is trimmed before the procedure', async () => {
    const req = create({ cFolder: '  Core Bundle 2  ' });
    const { next } = await run(req);
    expect(next).toHaveBeenCalledTimes(1);
    expect(req.body.cFolder).toBe('Core Bundle 2');
  });

  it('the permission check failing: refused, nothing made (fails closed)', async () => {
    setWorld({ down: true });
    const { res, next } = await run(create());
    expect(res.statusCode).toBe(403);
    expect(next).not.toHaveBeenCalled();
    // a section named with the request is looked up first: that failing says so
    const r2 = await run(rename());
    expect(r2.res.statusCode).toBe(403);
    expect(r2.res.body).toEqual(refused(DOCS_NOT_CHECKED));
    expect(r2.next).not.toHaveBeenCalled();
  });
});

describe('sectionbuilder: rename a section (E)', () => {
  it.each([[SEC_GEN, 'M'], [SEC_CORE, 'CO']])('a case admin with Rename renames %s', async (sec, type) => {
    const { res, next } = await run(rename({ nSectionid: sec, cFoldertype: type }));
    expect(res.status).not.toHaveBeenCalled();
    expect(next).toHaveBeenCalledTimes(1);
  });

  it('without Rename: refused with the key', async () => {
    setWorld({ keys: [VIEW, DOCS.CREATE_FOLDER] });
    const { res } = await run(rename());
    expect(res.body).toEqual(denied(DOCS.RENAME));
  });

  it('the Master Bundle is never renamed here, by a super admin either', async () => {
    for (const isAdmin of [false, true]) {
      const { res, next } = await run(rename({ nSectionid: SEC_MB, cFoldertype: 'MB' }, isAdmin));
      expect(res.statusCode).toBe(403);
      expect(res.body).toEqual(refused(SECTION_REFUSAL.TYPE));
      expect(next).not.toHaveBeenCalled();
    }
  });

  it('a person\'s own section is not a case section', async () => {
    const { res, next } = await run(rename({ nSectionid: SEC_MINE, cFoldertype: 'CF' }, true));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(refused(SECTION_REFUSAL.TYPE));
    expect(next).not.toHaveBeenCalled();
  });

  it('a section of another case: refused', async () => {
    const { res, next } = await run(rename({ nSectionid: SEC_OTHER }));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(refused(DOCS_NOT_ONE_CASE));
    expect(next).not.toHaveBeenCalled();
  });

  it('no section named, or one that is not there: refused', async () => {
    for (const nSectionid of [undefined, '9f9f9f9f-9f9f-4f9f-8f9f-9f9f9f9f9f9f']) {
      const { res, next } = await run(rename({ nSectionid }, true));
      expect(res.statusCode).toBe(403);
      expect(next).not.toHaveBeenCalled();
    }
  });
});

describe('sectionbuilder: delete (D) and anything else', () => {
  it('a case admin cannot delete a section', async () => {
    const { res, next } = await run(rename({ permission: 'D' }));
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(refused(SECTION_REFUSAL.DELETE));
    expect(next).not.toHaveBeenCalled();
  });

  it('a super admin delete is left as it was (super admin only)', async () => {
    const { next } = await run(rename({ permission: 'D' }, true));
    expect(next).toHaveBeenCalledTimes(1);
  });

  it.each(['X', '', undefined])('permission %p is refused', async (permission) => {
    for (const isAdmin of [false, true]) {
      const { res, next } = await run(create({ permission }, isAdmin));
      expect(res.statusCode).toBe(403);
      expect(next).not.toHaveBeenCalled();
    }
  });
});
