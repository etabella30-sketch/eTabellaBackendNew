import { UpdatefileinfoService } from './updatefileinfo.service';

/**
 * BT-2 (big tests 2026-12-18): the resume check looked up each entry's row with Array.find over all rows,
 * about 1.25 billion comparisons for a 50,000-entry ZIP. It now uses a lookup table.
 */
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OWNER = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const SECTION = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const idOf = (i: number) => `${String(i).padStart(8, '0')}-bbbb-4bbb-8bbb-bbbbbbbbbbbb`;

function service(rows: any[]) {
  const db = { rowQuery: jest.fn()
    .mockResolvedValueOnce({ success: true, data: [{ nJobid: 'job' }] })
    .mockResolvedValueOnce({ success: true, data: rows }) };
  return { svc: new UpdatefileinfoService(db as any), db };
}

const detail: any = { nJobid: 'job', nUDid: 'ud', nUPid: 'up', nCaseid: CASE, nUserid: OWNER,
  nSectionid: SECTION, nBundleid: null, cPath: 'doc/x.zip', identifier: 'zip-1' };

describe('ZIP resume check speed (BT-2)', () => {
  it('checks 50,000 entries quickly', async () => {
    const n = 50_000;
    const entries = Array.from({ length: n }, (_, i) => ({ nBundledetailid: idOf(i), cSavepath: `doc/case${CASE}/dc_${i}.pdf` }));
    // Rows come back in another order than the entries, as a database may return them.
    const rows = entries.map(e => ({ nBundledetailid: e.nBundledetailid, nCreateId: OWNER, nSectionid: SECTION,
      nBundleid: null, cPath: e.cSavepath, cStatus: 'P', nCaseid: CASE })).reverse();
    const { svc } = service(rows);
    const started = Date.now();
    await expect(svc.validateZipExtraction(detail, entries)).resolves.toBe(true);
    expect(Date.now() - started).toBeLessThan(2_000);
  }, 60_000);

  it('still refuses an entry whose row belongs to another case', async () => {
    const entries = [0, 1].map(i => ({ nBundledetailid: idOf(i), cSavepath: `doc/case${CASE}/dc_${i}.pdf` }));
    const rows = entries.map(e => ({ nBundledetailid: e.nBundledetailid, nCreateId: OWNER, nSectionid: SECTION,
      nBundleid: null, cPath: e.cSavepath, cStatus: 'P', nCaseid: CASE }));
    rows[1].nCaseid = 'ffffffff-ffff-4fff-8fff-ffffffffffff';
    const { svc } = service(rows);
    await expect(svc.validateZipExtraction(detail, entries)).rejects.toThrow('does not match its upload');
  });

  it('still refuses when a row is missing for an entry', async () => {
    const entries = [0, 1].map(i => ({ nBundledetailid: idOf(i), cSavepath: `doc/case${CASE}/dc_${i}.pdf` }));
    const rows = [{ nBundledetailid: idOf(0), nCreateId: OWNER, nSectionid: SECTION, nBundleid: null,
      cPath: entries[0].cSavepath, cStatus: 'P', nCaseid: CASE },
    { nBundledetailid: idOf(9), nCreateId: OWNER, nSectionid: SECTION, nBundleid: null,
      cPath: entries[1].cSavepath, cStatus: 'P', nCaseid: CASE }];
    const { svc } = service(rows);
    await expect(svc.validateZipExtraction(detail, entries)).rejects.toThrow('does not match its upload');
  });
});
