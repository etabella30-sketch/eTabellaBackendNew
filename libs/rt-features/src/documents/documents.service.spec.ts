import { Caller, SpExecutor, SpOutcome } from '@app/api-kernel';

import { DOCUMENTS_FAILED, DOCUMENTS_SP, DocumentsOptions, DocumentsService, FILE_NOT_ACCESSIBLE, sortSections, withSearchBundleScope } from './documents.service';
import { CONFORMANCE_BUNDLE, CONFORMANCE_CALLER, CONFORMANCE_CASE, CONFORMANCE_FILE, CONFORMANCE_SECTION, expectConformantSections, FILE_ROW, SECTION_ROWS } from './testing/conformance';

/*
 * The live executor against a fake of the SP port, call for call coreapi's BundleCreationService of 2026-10-07: the
 * SP each read calls with the caller under both identity keys, the sections sorted, user sections with both cursors,
 * the elastic schema for an elastic folder read, the folder scope mirrored into jFilter for a search, the file access
 * gate when the host switches it on, and the one DomainError every failed call becomes.
 */

const caller: Caller = { userId: CONFORMANCE_CALLER, family: 'cloud-jwt', isPlatformAdmin: false, caseScope: 'membership' };

function world(answers: Record<string, SpOutcome<unknown>> = {}, options?: DocumentsOptions) {
  const calls: unknown[][] = [];
  const sp: SpExecutor = {
    call: async (fn, params, schema) => {
      calls.push([fn, params, schema]);
      return (answers[fn] ?? { ok: true, cursors: [[]] }) as never;
    },
  };
  return { service: new DocumentsService(sp, options), calls };
}

describe('DocumentsService (the live executor)', () => {
  it('sections: et_admin_sections with the caller under both keys, the rows in the Evidence type order (G2 conformance)', async () => {
    const w = world({ [DOCUMENTS_SP.sections]: { ok: true, cursors: [SECTION_ROWS] } });
    expectConformantSections(await w.service.sections(caller, { nCaseid: CONFORMANCE_CASE, nMasterid: 'forged' }));
    expect(w.calls).toEqual([[DOCUMENTS_SP.sections, { nCaseid: CONFORMANCE_CASE, nMasterid: CONFORMANCE_CALLER, nUserid: CONFORMANCE_CALLER }, undefined]]);
    expect(sortSections([])).toEqual([]);
  });

  it('userSections: et_user_sections with ref 2, both cursors answered as they came', async () => {
    const cursors = [[{ nSectionid: CONFORMANCE_SECTION }], [{ cType: 'TF' }]];
    const w = world({ [DOCUMENTS_SP.userSections]: { ok: true, cursors } });
    await expect(w.service.userSections(caller, { nCaseid: CONFORMANCE_CASE })).resolves.toEqual(cursors);
    expect(w.calls[0]).toEqual([DOCUMENTS_SP.userSections, { nCaseid: CONFORMANCE_CASE, nMasterid: CONFORMANCE_CALLER, nUserid: CONFORMANCE_CALLER, ref: 2 }, undefined]);
  });

  it('bundles: et_bundles on public, on the elastic schema when the body carries jElasticBundles', async () => {
    const rows = [{ nBundleid: CONFORMANCE_BUNDLE, cBundlename: 'Correspondence' }];
    const w = world({ [DOCUMENTS_SP.bundles]: { ok: true, cursors: [rows] } });
    await expect(w.service.bundles(caller, { nSectionid: CONFORMANCE_SECTION, pageNumber: 1 })).resolves.toEqual(rows);
    await w.service.bundles(caller, { nSectionid: CONFORMANCE_SECTION, pageNumber: 1, jElasticBundles: '["x"]' });
    expect(w.calls.map((c) => c[2])).toEqual([undefined, 'elastic']);
    expect(w.calls[1][1]).toMatchObject({ jElasticBundles: '["x"]', nMasterid: CONFORMANCE_CALLER });
  });

  it('bundleDetail and bundleDetailSearch: the search mirrors a top-level nBundleid into jFilter (cLocation T) unless jFilter already scopes', async () => {
    const w = world();
    await w.service.bundleDetail(caller, { nSectionid: CONFORMANCE_SECTION, nBundleid: CONFORMANCE_BUNDLE, pageNumber: 2 });
    expect(w.calls[0]).toEqual([DOCUMENTS_SP.bundleDetail, { nSectionid: CONFORMANCE_SECTION, nBundleid: CONFORMANCE_BUNDLE, pageNumber: 2, nMasterid: CONFORMANCE_CALLER, nUserid: CONFORMANCE_CALLER }, undefined]);
    await w.service.bundleDetailSearch(caller, { nSectionid: CONFORMANCE_SECTION, nBundleid: CONFORMANCE_BUNDLE, pageNumber: 1, cSearch: 'yard' });
    expect(w.calls[1][0]).toBe(DOCUMENTS_SP.bundleDetailSearch);
    expect(JSON.parse((w.calls[1][1] as { jFilter: string }).jFilter)).toEqual({ cLocation: 'T', nBundleid: CONFORMANCE_BUNDLE });
    expect(withSearchBundleScope({ nSectionid: CONFORMANCE_SECTION, pageNumber: 1 })).toEqual({ nSectionid: CONFORMANCE_SECTION, pageNumber: 1 });
    expect(withSearchBundleScope({ nSectionid: CONFORMANCE_SECTION, nBundleid: CONFORMANCE_BUNDLE, pageNumber: 1, jFilter: '{"cLocation":"S"}' }).jFilter).toBe('{"cLocation":"S"}');
    expect(JSON.parse(withSearchBundleScope({ nSectionid: CONFORMANCE_SECTION, nBundleid: CONFORMANCE_BUNDLE, pageNumber: 1, jFilter: '{"cFiletype":"pdf"}' }).jFilter!)).toEqual({ cFiletype: 'pdf', cLocation: 'T', nBundleid: CONFORMANCE_BUNDLE });
    expect(JSON.parse(withSearchBundleScope({ nSectionid: CONFORMANCE_SECTION, nBundleid: CONFORMANCE_BUNDLE, pageNumber: 1, jFilter: 'not json' }).jFilter!)).toEqual({ cLocation: 'T', nBundleid: CONFORMANCE_BUNDLE });
  });

  it('bundleDetailSearch: "this folder and below" (cLocation S), the Advanced Search fields and the date range reach the SP unchanged (search 2026-12-15)', async () => {
    const w = world();
    const jFilter = JSON.stringify({ cLocation: 'S', nBundleid: CONFORMANCE_BUNDLE });
    const cFields = JSON.stringify({ cTab: 'A3', cFilename: "Tribunal's" });
    await w.service.bundleDetailSearch(caller, { nSectionid: CONFORMANCE_SECTION, nBundleid: CONFORMANCE_BUNDLE, pageNumber: 1, jFilter, cFields, dFrom: '2015-01-01', dTo: '2016-12-31' });
    expect(w.calls[0][0]).toBe(DOCUMENTS_SP.bundleDetailSearch);
    expect(w.calls[0][1]).toMatchObject({ jFilter, cFields, dFrom: '2015-01-01', dTo: '2016-12-31', nMasterid: CONFORMANCE_CALLER });
  });

  it('bundleDetailSearch refuses Advanced Search fields or a date the procedure must not see, before calling it', async () => {
    const w = world();
    await expect(w.service.bundleDetailSearch(caller, { nSectionid: CONFORMANCE_SECTION, pageNumber: 1, cFields: JSON.stringify({ 'cTab" or true --': 'x' }) })).rejects.toThrow();
    await expect(w.service.bundleDetailSearch(caller, { nSectionid: CONFORMANCE_SECTION, pageNumber: 1, dFrom: "2025-01-01'; drop table x" })).rejects.toThrow();
    expect(w.calls).toEqual([]);
  });

  it('folderSearch and bundleIndex call their SPs with the caller', async () => {
    const w = world();
    await w.service.folderSearch(caller, { nCaseid: CONFORMANCE_CASE, cSearch: 'yard' });
    await w.service.bundleIndex(caller, { nSectionid: CONFORMANCE_SECTION, nCaseid: CONFORMANCE_CASE, pageNumber: 1, perPage: 80, cSearch: 'D-14' });
    expect(w.calls.map((c) => c[0])).toEqual([DOCUMENTS_SP.folderSearch, DOCUMENTS_SP.bundleIndex]);
    expect(w.calls[1][1]).toMatchObject({ nSectionid: CONFORMANCE_SECTION, cSearch: 'D-14', nMasterid: CONFORMANCE_CALLER });
  });

  it('fileData: et_get_filedata; with the access gate on, et_can_access_filedata first and the refusal row when it says no', async () => {
    const off = world({ [DOCUMENTS_SP.fileData]: { ok: true, cursors: [[FILE_ROW]] } });
    await expect(off.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual([FILE_ROW]);
    expect(off.calls.map((c) => c[0])).toEqual([DOCUMENTS_SP.fileData]);
    const allowed = world({ [DOCUMENTS_SP.fileAccess]: { ok: true, cursors: [[{ allowed: true }]] }, [DOCUMENTS_SP.fileData]: { ok: true, cursors: [[FILE_ROW]] } }, { fileAccessGuard: true });
    await expect(allowed.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual([FILE_ROW]);
    expect(allowed.calls[0]).toEqual([DOCUMENTS_SP.fileAccess, { nMasterid: CONFORMANCE_CALLER, nBundledetailid: CONFORMANCE_FILE }, undefined]);
    const refused = world({ [DOCUMENTS_SP.fileAccess]: { ok: true, cursors: [[{ allowed: false }]] } }, { fileAccessGuard: true });
    await expect(refused.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual({ msg: -1, value: FILE_NOT_ACCESSIBLE });
    expect(refused.calls.map((c) => c[0])).toEqual([DOCUMENTS_SP.fileAccess]);
    const failedGate = world({ [DOCUMENTS_SP.fileAccess]: { ok: false, error: 'db down' } }, { fileAccessGuard: true });
    await expect(failedGate.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual({ msg: -1, value: FILE_NOT_ACCESSIBLE });
  });

  it('fileData with the gate on and a tab: the gate is asked about the tab in the case et_get_filedata will search', async () => {
    const answers = { [DOCUMENTS_SP.fileAccess]: { ok: true, cursors: [[{ allowed: true }]] }, [DOCUMENTS_SP.fileData]: { ok: true, cursors: [[FILE_ROW]] } } as const;
    // A tab makes et_get_filedata read by tab within nCaseid (coalesce(cTab,'') != '', so a blank-but-set tab too):
    // asking the gate about the id instead would let an open id carry a hidden document's tab (S2 Phase 2, 2026-12-16).
    for (const cTab of ['D-14', '  ']) {
      const w = world(answers, { fileAccessGuard: true });
      await w.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE, cTab, nCaseid: CONFORMANCE_CASE });
      expect(w.calls[0]).toEqual([DOCUMENTS_SP.fileAccess, { nMasterid: CONFORMANCE_CALLER, cTab, nCaseid: CONFORMANCE_CASE }, undefined]);
    }
    const empty = world(answers, { fileAccessGuard: true });
    await empty.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE, cTab: '', nCaseid: CONFORMANCE_CASE });
    expect(empty.calls[0]).toEqual([DOCUMENTS_SP.fileAccess, { nMasterid: CONFORMANCE_CALLER, nBundledetailid: CONFORMANCE_FILE }, undefined]);
  });

  describe('fileData signed links (signed-doc-links plan, Phase 2)', () => {
    const SECOND_ROW = Object.freeze({ ...FILE_ROW, nBundledetailid: 'second', cPath: 'doc/case139/dc_01714564036291.pdf' });
    const allowedAnswers = (rows: unknown) => ({
      [DOCUMENTS_SP.fileAccess]: { ok: true, cursors: [[{ allowed: true }]] },
      [DOCUMENTS_SP.fileData]: { ok: true, cursors: [rows] },
    } as Record<string, SpOutcome<unknown>>);
    function signer(answer: (key: string) => Promise<string | null> = async (key) => `https://signed.test/${key}`) {
      const keys: string[] = [];
      return { keys, linkSigner: { sign: async (key: string) => { keys.push(key); return answer(key); } } };
    }

    it('adds cUrl to every row the signer signs, keeps cPath, only after the gate allowed the document', async () => {
      const s = signer();
      const w = world(allowedAnswers([FILE_ROW, SECOND_ROW]), { fileAccessGuard: true, linkSigner: s.linkSigner });
      await expect(w.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual([
        { ...FILE_ROW, cUrl: `https://signed.test/${FILE_ROW.cPath}` },
        { ...SECOND_ROW, cUrl: 'https://signed.test/doc/case139/dc_01714564036291.pdf' },
      ]);
      expect(w.calls.map((c) => c[0])).toEqual([DOCUMENTS_SP.fileAccess, DOCUMENTS_SP.fileData]);
      expect(s.keys).toEqual([FILE_ROW.cPath, SECOND_ROW.cPath]);
    });

    it('issues no link while the per-document gate is off, even with a signer (owner D9)', async () => {
      const s = signer();
      const w = world({ [DOCUMENTS_SP.fileData]: { ok: true, cursors: [[FILE_ROW]] } }, { fileAccessGuard: false, linkSigner: s.linkSigner });
      await expect(w.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual([FILE_ROW]);
      expect(s.keys).toEqual([]);
    });

    it('signs nothing for a refused document', async () => {
      const s = signer();
      const w = world({ [DOCUMENTS_SP.fileAccess]: { ok: true, cursors: [[{ allowed: false }]] } }, { fileAccessGuard: true, linkSigner: s.linkSigner });
      await expect(w.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual({ msg: -1, value: FILE_NOT_ACCESSIBLE });
      expect(s.keys).toEqual([]);
    });

    it('leaves a row without cUrl when the signer gives no link or fails, and never fails the read', async () => {
      const s = signer(async (key) => {
        if (key === FILE_ROW.cPath) return null;
        throw new Error('signer broke');
      });
      const w = world(allowedAnswers([FILE_ROW, SECOND_ROW]), { fileAccessGuard: true, linkSigner: s.linkSigner });
      const answer = (await w.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })) as Array<Record<string, unknown>>;
      expect(answer).toEqual([FILE_ROW, SECOND_ROW]);
      expect(answer.every((row) => !('cUrl' in row))).toBe(true);
    });

    it('signs only string paths, and never overwrites a cUrl the procedure gave', async () => {
      const s = signer();
      const rows = [{ ...FILE_ROW, cPath: null }, { ...FILE_ROW, cPath: 42 }, { ...SECOND_ROW, cUrl: 'from-sp' }, 'not a row', null];
      const w = world(allowedAnswers(rows), { fileAccessGuard: true, linkSigner: s.linkSigner });
      await expect(w.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual(rows);
      expect(s.keys).toEqual([]);
    });

    it('answers exactly as before with no signer, and leaves a cursor that is not a list alone', async () => {
      const plain = world(allowedAnswers([FILE_ROW]), { fileAccessGuard: true });
      const rows = await plain.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE });
      expect(rows).toEqual([FILE_ROW]);
      expect((rows as unknown[])[0]).toBe(FILE_ROW);
      const s = signer();
      const odd = world(allowedAnswers({ msg: 1 }), { fileAccessGuard: true, linkSigner: s.linkSigner });
      await expect(odd.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE })).resolves.toEqual({ msg: 1 });
      expect(s.keys).toEqual([]);
    });

    it('with a tab, the gate is asked about the tab before any link is signed, and a refused tab gets none', async () => {
      const s = signer();
      const refused = world({ [DOCUMENTS_SP.fileAccess]: { ok: true, cursors: [[{ allowed: false }]] } }, { fileAccessGuard: true, linkSigner: s.linkSigner });
      await expect(refused.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE, cTab: 'D-14', nCaseid: CONFORMANCE_CASE })).resolves.toEqual({ msg: -1, value: FILE_NOT_ACCESSIBLE });
      expect(refused.calls).toEqual([[DOCUMENTS_SP.fileAccess, { nMasterid: CONFORMANCE_CALLER, cTab: 'D-14', nCaseid: CONFORMANCE_CASE }, undefined]]);
      expect(s.keys).toEqual([]);
      const allowed = world(allowedAnswers([FILE_ROW]), { fileAccessGuard: true, linkSigner: s.linkSigner });
      await expect(allowed.service.fileData(caller, { nBundledetailid: CONFORMANCE_FILE, cTab: 'D-14', nCaseid: CONFORMANCE_CASE })).resolves.toEqual([{ ...FILE_ROW, cUrl: `https://signed.test/${FILE_ROW.cPath}` }]);
      expect(allowed.calls[0]).toEqual([DOCUMENTS_SP.fileAccess, { nMasterid: CONFORMANCE_CALLER, cTab: 'D-14', nCaseid: CONFORMANCE_CASE }, undefined]);
    });
  });

  it('a failed call is upstream with what the SP said', async () => {
    const w = world({ [DOCUMENTS_SP.folderSearch]: { ok: false, error: 'db said no' } });
    await expect(w.service.folderSearch(caller, { nCaseid: CONFORMANCE_CASE, cSearch: 'x' })).rejects.toMatchObject({ code: 'upstream', message: DOCUMENTS_FAILED, detail: { error: 'db said no' } });
    const sections = world({ [DOCUMENTS_SP.userSections]: { ok: false, error: 'db said no' } });
    await expect(sections.service.userSections(caller, { nCaseid: CONFORMANCE_CASE })).rejects.toMatchObject({ code: 'upstream' });
  });
});
