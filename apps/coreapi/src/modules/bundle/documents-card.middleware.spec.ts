import { CASE_OF_REF_SQL } from '@app/permissions';
import {
  BUNDLE_SECTION_SQL, DOCS, DOCS_DENIED, DOCS_NOT_CHECKED, DOCS_NOT_ONE_CASE, PRIVATE_FOLDER_REFUSAL, SECTION_SQL,
  DocsColumnsMiddleware, DocsCopyMiddleware, DocsEditDetailsMiddleware, DocsFolderMiddleware, DocsImportTabsMiddleware,
  DocsMoveMiddleware, DocsReferencesMiddleware, DocsRenameFileMiddleware,
} from './documents-card.middleware';

/**
 * Documents card (plan 2026-12-11-documents-card, owner D1 (a)): the Document Store writes need an active case admin of
 * the case with View case and the function's key on; every id the request names must be in that one case; a private
 * section's folders (app side) stay with their owner or a case admin; a super admin is unchanged.
 */
const CASE = '33333333-3333-4333-8333-333333333333';
const OTHER_CASE = '44444444-4444-4444-8444-444444444444';
const ME = '11111111-1111-4111-8111-111111111111';
const PEER = '22222222-2222-4222-8222-222222222222';
const SEC_MB = '5a5a5a5a-5a5a-4a5a-8a5a-5a5a5a5a5a5a';
const SEC_MINE = '5b5b5b5b-5b5b-4b5b-8b5b-5b5b5b5b5b5b';
const SEC_PEER = '5c5c5c5c-5c5c-4c5c-8c5c-5c5c5c5c5c5c';
const SEC_OTHER = '5d5d5d5d-5d5d-4d5d-8d5d-5d5d5d5d5d5d';
const B_MB = '6a6a6a6a-6a6a-4a6a-8a6a-6a6a6a6a6a6a';
const B_MINE = '6b6b6b6b-6b6b-4b6b-8b6b-6b6b6b6b6b6b';
const B_OTHER = '6d6d6d6d-6d6d-4d6d-8d6d-6d6d6d6d6d6d';
const F_MB = '7a7a7a7a-7a7a-4a7a-8a7a-7a7a7a7a7a7a';
const F_OTHER = '7d7d7d7d-7d7d-4d7d-8d7d-7d7d7d7d7d7d';
const VIEW = 'case.view_case';

interface World { adminOf: string[]; keys: string[]; down?: boolean }
let world: World;
const SECTIONS: Record<string, { nCaseid: string; nUserid: string | null }> = {
  [SEC_MB]: { nCaseid: CASE, nUserid: null }, [SEC_MINE]: { nCaseid: CASE, nUserid: ME },
  [SEC_PEER]: { nCaseid: CASE, nUserid: PEER }, [SEC_OTHER]: { nCaseid: OTHER_CASE, nUserid: null },
};
const BUNDLES: Record<string, string> = { [B_MB]: SEC_MB, [B_MINE]: SEC_MINE, [B_OTHER]: SEC_OTHER };
const FILES: Record<string, string> = { [F_MB]: SEC_MB, [F_OTHER]: SEC_OTHER };
const ok = (data: unknown[]) => ({ success: true, data });
const stub = {
  rowQuery: jest.fn(async (sql: string, params: any[] = []): Promise<any> => {
    if (world.down) return { success: false, error: 'down' };
    const id = String(params[0]);
    if (/et_my_case_allows/.test(sql)) return ok([{ ok: world.keys.includes(String(params[2])) }]);
    if (/"nRoleid" = \$3 and "cStatus"/.test(sql)) return ok(world.adminOf.includes(id) ? [{ '?column?': 1 }] : []);
    if (sql === CASE_OF_REF_SQL.section) return ok(SECTIONS[id] ? [{ nCaseid: SECTIONS[id].nCaseid }] : []);
    if (sql === CASE_OF_REF_SQL.bundle) return ok(BUNDLES[id] ? [{ nCaseid: SECTIONS[BUNDLES[id]].nCaseid }] : []);
    if (sql === CASE_OF_REF_SQL.bundleDetail) return ok(FILES[id] ? [{ nCaseid: SECTIONS[FILES[id]].nCaseid }] : []);
    if (sql === SECTION_SQL) return ok(SECTIONS[id] ? [{ nSectionid: id, ...SECTIONS[id] }] : []);
    if (sql === BUNDLE_SECTION_SQL) return ok(BUNDLES[id] ? [{ nSectionid: BUNDLES[id], ...SECTIONS[BUNDLES[id]] }] : []);
    throw new Error(`unexpected SQL: ${sql}`);
  }),
};
const db = stub as any;

function run(mw: { use: (req: any, res: any, next: any) => unknown }, req: any) {
  const res: any = { statusCode: 200, body: undefined as unknown };
  res.status = jest.fn((s: number) => { res.statusCode = s; return res; });
  res.json = jest.fn((b: unknown) => { res.body = b; return res; });
  const next = jest.fn();
  return Promise.resolve(mw.use(req, res, next)).then(() => ({ res, next }));
}
const ALL = [VIEW, ...Object.values(DOCS)];
const setWorld = (more: Partial<World> = {}) => { world = { adminOf: [CASE], keys: ALL, ...more }; };
const req = (body: object, isAdmin = false) => ({ isAdmin, body: { nMasterid: ME, ...body } });
const denied = (key: string) => ({ message: DOCS_DENIED[key], cCode: 'permission_denied', cKey: key });

beforeEach(() => { stub.rowQuery.mockClear(); setWorld(); });

describe('Document Store writes: case admin, View case and the key, one case', () => {
  const routes: ReadonlyArray<[string, new (d: any) => any, object, string]> = [
    ['renamefile', DocsRenameFileMiddleware, { nCaseid: CASE, nBundledetailid: F_MB, nSectionid: SEC_MB, cFilename: 'x' }, DOCS.RENAME],
    ['updatebundledetail', DocsEditDetailsMiddleware, { nBundledetailid: F_MB, cFilename: 'x' }, DOCS.EDIT_DETAILS],
    ['updatetab', DocsReferencesMiddleware, { nBundledetailid: F_MB, nBundleid: B_MB, nSectionid: SEC_MB, cTab: '1' }, DOCS.EDIT_REFERENCES],
    ['updatetag', DocsReferencesMiddleware, { nBundleid: B_MB, cBundletag: 'A' }, DOCS.EDIT_REFERENCES],
    ['updatedetails', DocsColumnsMiddleware, { nCaseid: CASE, nSectionid: SEC_MB, jFiles: [], jFolders: [] }, DOCS.EDIT_COLUMNS],
    ['movefiles', DocsMoveMiddleware, { nCaseid: CASE, jFiles: [F_MB], jFolders: [], nToSectionid: SEC_MB }, DOCS.MOVE],
    ['copyfiles', DocsCopyMiddleware, { nCaseid: CASE, jFiles: [F_MB], jFolders: [], nToSectionid: SEC_MB, nToBundleid: B_MB }, DOCS.COPY],
    ['updatetabs', DocsImportTabsMiddleware, { nCaseid: CASE, nSectionid: SEC_MB, jTabs: [] }, DOCS.IMPORT_TABS],
  ];

  it.each(routes)('%s: a super admin goes through without a check', async (_r, Mw, body) => {
    const { next } = await run(new Mw(db), req(body, true));
    expect(next).toHaveBeenCalled();
    expect(stub.rowQuery).not.toHaveBeenCalled();
  });

  it.each(routes)('%s: a case admin with View case and its key goes through', async (_r, Mw, body) => {
    expect((await run(new Mw(db), req(body))).next).toHaveBeenCalled();
  });

  it.each(routes)('%s: without its key, 403 with the sentence and the key; nothing reaches the route', async (_r, Mw, body, key) => {
    setWorld({ keys: ALL.filter((k) => k !== key) });
    const { res, next } = await run(new Mw(db), req(body));
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual(denied(key));
  });

  it.each(routes)('%s: without View case, refused for View case first', async (_r, Mw, body) => {
    setWorld({ keys: ALL.filter((k) => k !== VIEW) });
    const { res } = await run(new Mw(db), req(body));
    expect(res.body).toEqual(expect.objectContaining({ cKey: VIEW }));
  });

  it.each(routes)('%s: someone who is not a case admin of the case is refused, keys or not', async (_r, Mw, body) => {
    setWorld({ adminOf: [] });
    const { res, next } = await run(new Mw(db), req(body));
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    expect(res.body).toEqual({ message: 'Case Admin rights required' });
  });

  it.each(routes)('%s: a database error refuses (an unanswered check never lets anyone through)', async (_r, Mw, body) => {
    setWorld({ down: true });
    const { res, next } = await run(new Mw(db), req(body));
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
  });

  it('an id of another case (a case admin of the named case only) is refused before any key is read', async () => {
    for (const [Mw, body] of [
      [DocsRenameFileMiddleware, { nCaseid: CASE, nBundledetailid: F_OTHER }],
      [DocsMoveMiddleware, { nCaseid: CASE, jFiles: [F_MB], jFolders: [], nToSectionid: SEC_OTHER }],
      [DocsCopyMiddleware, { nCaseid: CASE, jFiles: [F_MB], jFolders: [], nToSectionid: SEC_MB, nToBundleid: B_OTHER }],
      [DocsColumnsMiddleware, { nCaseid: CASE, nSectionid: SEC_OTHER, jFiles: [], jFolders: [] }],
    ] as const) {
      stub.rowQuery.mockClear();
      const { res, next } = await run(new (Mw as any)(db), req(body));
      expect(next).not.toHaveBeenCalled();
      expect(res.body).toEqual({ message: DOCS_NOT_ONE_CASE, cCode: 'permission_denied' });
      expect(stub.rowQuery.mock.calls.some(([sql]) => /et_my_case_allows/.test(sql))).toBe(false);
    }
  });

  it('an id that is in no case, or no id at all, is refused', async () => {
    const unknown = '99999999-9999-4999-8999-999999999999';
    expect((await run(new DocsEditDetailsMiddleware(db), req({ nBundledetailid: unknown }))).res.body)
      .toEqual({ message: DOCS_NOT_ONE_CASE, cCode: 'permission_denied' });
    expect((await run(new DocsEditDetailsMiddleware(db), req({ cFilename: 'x' }))).res.body)
      .toEqual({ message: DOCS_NOT_ONE_CASE, cCode: 'permission_denied' });
  });

  it('the database-error refusal asks to try again', async () => {
    setWorld({ down: true });
    expect((await run(new DocsEditDetailsMiddleware(db), req({ nBundledetailid: F_MB }))).res.body)
      .toEqual({ message: DOCS_NOT_CHECKED, cCode: 'permission_denied' });
  });
});

describe('bundlebuilder: folders', () => {
  const mw = () => new DocsFolderMiddleware(db);

  it('a new folder in a shared section (Master Bundle) needs Create folder', async () => {
    const body = { nCaseid: CASE, nSectionid: SEC_MB, cBundlename: 'New', permission: 'N' };
    expect((await run(mw(), req(body))).next).toHaveBeenCalled();
    setWorld({ keys: ALL.filter((k) => k !== DOCS.CREATE_FOLDER) });
    expect((await run(mw(), req(body))).res.body).toEqual(denied(DOCS.CREATE_FOLDER));
  });

  it('renaming a folder of a shared section needs Rename, read from the folder itself', async () => {
    const body = { nCaseid: CASE, nBundleid: B_MB, cBundlename: 'Renamed', permission: 'E' };
    expect((await run(mw(), req(body))).next).toHaveBeenCalled();
    setWorld({ keys: ALL.filter((k) => k !== DOCS.RENAME) });
    expect((await run(mw(), req(body))).res.body).toEqual(denied(DOCS.RENAME));
  });

  it('a member keeps their own Private Bundle folders (app side, no key yet); a case admin may too; nobody else', async () => {
    setWorld({ adminOf: [], keys: [] });
    expect((await run(mw(), req({ nCaseid: CASE, nSectionid: SEC_MINE, cBundlename: 'Mine', permission: 'N' }))).next).toHaveBeenCalled();
    expect((await run(mw(), req({ nCaseid: CASE, nBundleid: B_MINE, cBundlename: 'Mine 2', permission: 'E' }))).next).toHaveBeenCalled();
    const peer = await run(mw(), req({ nCaseid: CASE, nSectionid: SEC_PEER, cBundlename: 'Theirs', permission: 'N' }));
    expect(peer.next).not.toHaveBeenCalled();
    expect(peer.res.body).toEqual({ message: PRIVATE_FOLDER_REFUSAL, cCode: 'not_owner' });
    setWorld({ adminOf: [CASE], keys: [] });
    expect((await run(mw(), req({ nCaseid: CASE, nSectionid: SEC_PEER, cBundlename: 'Theirs', permission: 'N' }))).next).toHaveBeenCalled();
  });

  it('a folder named with a section it is not in, or a parent folder of another section, is refused', async () => {
    const wrongSection = await run(mw(), req({ nCaseid: CASE, nSectionid: SEC_MINE, nBundleid: B_MB, cBundlename: 'x', permission: 'E' }));
    expect(wrongSection.next).not.toHaveBeenCalled();
    expect(wrongSection.res.statusCode).toBe(403);
    const wrongParent = await run(mw(), req({ nCaseid: CASE, nSectionid: SEC_MINE, nParentBundleid: B_MB, cBundlename: 'x', permission: 'N' }));
    expect(wrongParent.next).not.toHaveBeenCalled();
    expect(wrongParent.res.statusCode).toBe(403);
  });

  it('a section or folder of another case than nCaseid is refused', async () => {
    const res = await run(mw(), req({ nCaseid: CASE, nSectionid: SEC_OTHER, cBundlename: 'x', permission: 'N' }));
    expect(res.res.body).toEqual({ message: DOCS_NOT_ONE_CASE, cCode: 'permission_denied' });
  });

  it('any other permission value is refused before the procedure; a super admin is unchanged', async () => {
    const res = await run(mw(), req({ nCaseid: CASE, nSectionid: SEC_MB, cBundlename: 'x', permission: 'D' }));
    expect(res.next).not.toHaveBeenCalled();
    expect(res.res.statusCode).toBe(403);
    expect((await run(mw(), req({ nCaseid: CASE, nSectionid: SEC_PEER, permission: 'N' }, true))).next).toHaveBeenCalled();
  });
});
