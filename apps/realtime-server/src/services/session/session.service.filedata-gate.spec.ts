import { SessionController } from '../../controllers/session/session.controller';
import { CASE_MEMBER_SQL, CASE_OF_BUNDLE_DETAIL_SQL } from './session-access-gate';
import { SessionService } from './session.service';

/*
 * S2 Phase 2 (2026-12-16): session/filedata and session/docinfobytab answered any document of a case the caller is on,
 * also one in a folder hidden from them or in another member's private section. With DOC_ACCESS_GUARD_ENABLED 'true'
 * (coreapi's switch for bundles/filedata) they ask et_can_access_filedata, after the case-membership check, about the
 * document(s) the reader SP would return: by tab within nCaseid when cTab is set (et_get_filedata's rule), else by id.
 * Refused: the route's own empty answer, and the reader SP does not run. Switched off: unchanged.
 * Real controller + service, DB mocked; the reader SPs return rows marked "secret".
 */

const ME = '11111111-1111-4111-8111-111111111111';
const CASE = '66666666-6666-4666-8666-666666666666';
const OTHER_CASE = '77777777-7777-4777-8777-777777777777';
const FILE = 'f1111111-1111-4111-8111-111111111111';
const SECRET: any[][] = [[{ secret: 'case data' }]];
const GATE = 'can_access_filedata';

function build(opts: { guard?: string; gate?: unknown } = {}) {
  const db = {
    rowQuery: jest.fn(async (text: string, params: any[]) => {
      const [id, user] = params;
      if (text === CASE_MEMBER_SQL) return { success: true, data: id === CASE && user === ME ? [{ '?column?': 1 }] : [] };
      if (text === CASE_OF_BUNDLE_DETAIL_SQL) return { success: true, data: id === FILE ? [{ nCaseid: CASE }] : [] };
      throw new Error(`unexpected query: ${text}`);
    }),
    executeRef: jest.fn(async (fn: string) => {
      if (fn === GATE) return 'gate' in opts ? opts.gate : { success: true, data: [[{ allowed: true }]] };
      return { success: true, data: SECRET };
    }),
  };
  const config = { get: (key: string) => (key === 'DOC_ACCESS_GUARD_ENABLED' ? opts.guard : undefined) };
  const svc: SessionService = new (SessionService as any)(db, {}, {}, {}, {}, {}, {}, config, {}, {}, {}, {});
  const ctrl = new SessionController(svc, {} as any, {} as any);
  const req = (user: any) => ({ user }) as any;
  return { db, ctrl, req };
}

const member = { userId: ME, isAdmin: false };
const admin = { userId: ME, isAdmin: true };
const spNames = (db: { executeRef: jest.Mock }) => db.executeRef.mock.calls.map((c) => c[0]);

describe('session/filedata: the open-document gate (DOC_ACCESS_GUARD_ENABLED)', () => {
  it.each([[undefined], ['false'], ['TRUE'], ['1'], [' true']])('switched off (%p): no gate, a member reads as before', async (guard) => {
    const { db, ctrl, req } = build({ guard });
    const res = await ctrl.getFiledata({ nBundledetailid: FILE } as any, req(member));
    expect(JSON.stringify(res)).toContain('secret');
    expect(spNames(db)).toEqual(['get_filedata']);
  });

  it('on, by id: asks the gate about that document for the token user, then reads', async () => {
    const { db, ctrl, req } = build({ guard: 'true' });
    const res = await ctrl.getFiledata({ nBundledetailid: FILE, nMasterid: 'forged' } as any, req(member));
    expect(JSON.stringify(res)).toContain('secret');
    expect(db.executeRef.mock.calls[0]).toEqual([GATE, { nMasterid: ME, nBundledetailid: FILE }]);
    expect(spNames(db)).toEqual([GATE, 'get_filedata']);
  });

  it('on, refused: the route\'s empty answer and et_get_filedata does not run (no RecentFiles row)', async () => {
    const { db, ctrl, req } = build({ guard: 'true', gate: { success: true, data: [[{ allowed: false }]] } });
    await expect(ctrl.getFiledata({ nBundledetailid: FILE } as any, req(member))).resolves.toEqual([]);
    expect(spNames(db)).toEqual([GATE]);
  });

  it.each([
    ['a failed call', { success: false, error: 'db down' }],
    ['no cursor', { success: true, data: [] }],
    ['an empty cursor', { success: true, data: [[]] }],
    ['allowed as text', { success: true, data: [[{ allowed: 'true' }]] }],
    ['nothing at all', undefined],
  ])('on, %s from the gate: refused', async (_label, gate) => {
    const { db, ctrl, req } = build({ guard: 'true', gate });
    await expect(ctrl.getFiledata({ nBundledetailid: FILE } as any, req(member))).resolves.toEqual([]);
    expect(spNames(db)).toEqual([GATE]);
  });

  it('on, a gate call that throws: refused', async () => {
    const { db, ctrl, req } = build({ guard: 'true' });
    db.executeRef.mockImplementationOnce(async () => { throw new Error('pool gone'); });
    await expect(ctrl.getFiledata({ nBundledetailid: FILE } as any, req(member))).resolves.toEqual([]);
    expect(spNames(db)).toEqual([GATE]);
  });

  it('on, by tab: asks about the tab in the case et_get_filedata will search (a blank-but-set tab included)', async () => {
    for (const cTab of ['A1', '  ']) {
      const { db, ctrl, req } = build({ guard: 'true' });
      await ctrl.getFiledata({ nBundledetailid: FILE, cTab, nCaseid: CASE } as any, req(member));
      expect(db.executeRef.mock.calls[0]).toEqual([GATE, { nMasterid: ME, cTab, nCaseid: CASE }]);
    }
  });

  it('on, an empty tab is a read by id', async () => {
    const { db, ctrl, req } = build({ guard: 'true' });
    await ctrl.getFiledata({ nBundledetailid: FILE, cTab: '', nCaseid: CASE } as any, req(member));
    expect(db.executeRef.mock.calls[0]).toEqual([GATE, { nMasterid: ME, nBundledetailid: FILE }]);
  });

  it('on, not on the case: the membership check refuses first, no gate', async () => {
    const { db, ctrl, req } = build({ guard: 'true' });
    await expect(ctrl.getFiledata({ cTab: 'A1', nCaseid: OTHER_CASE } as any, req(member))).resolves.toEqual([]);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('on, a global admin: no membership lookup, but the gate still runs (a file hide binds a super admin too)', async () => {
    const { db, ctrl, req } = build({ guard: 'true', gate: { success: true, data: [[{ allowed: false }]] } });
    await expect(ctrl.getFiledata({ nBundledetailid: FILE } as any, req(admin))).resolves.toEqual([]);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(spNames(db)).toEqual([GATE]);
  });
});

describe('session/docinfobytab: the open-document gate', () => {
  it('off: unchanged', async () => {
    const { db, ctrl, req } = build();
    await ctrl.getDocInfobyTab({ cTab: 'A1', nCaseid: CASE } as any, req(member));
    expect(spNames(db)).toEqual(['realtime_docinfo_by_tab']);
  });

  it('on: asks about the tab in that case; refused = the route\'s failure shape, no SP', async () => {
    const allowed = build({ guard: 'true' });
    await allowed.ctrl.getDocInfobyTab({ cTab: 'A1', nCaseid: CASE } as any, allowed.req(member));
    expect(allowed.db.executeRef.mock.calls[0]).toEqual([GATE, { nMasterid: ME, cTab: 'A1', nCaseid: CASE }]);
    expect(spNames(allowed.db)).toEqual([GATE, 'realtime_docinfo_by_tab']);
    const refused = build({ guard: 'true', gate: { success: true, data: [[{ allowed: false }]] } });
    await expect(refused.ctrl.getDocInfobyTab({ cTab: 'A1', nCaseid: CASE } as any, refused.req(member))).resolves.toEqual({ msg: -1, value: 'Failed to fetch' });
    expect(spNames(refused.db)).toEqual([GATE]);
  });
});

describe('session/getDocinfo with the switch on', () => {
  it('needs no gate of its own: et_individual_doc_info leaves out what the caller may not see', async () => {
    const { db, ctrl, req } = build({ guard: 'true' });
    await ctrl.getDocinfo({ nBundledetailid: FILE } as any, req(member));
    expect(spNames(db)).toEqual(['individual_doc_info']);
  });
});
