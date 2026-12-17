/**
 * ZIP entries and the load file (upload redesign 2026-12-17): a ZIP entry's details are recorded against the stored file
 * of that entry (et_upload_loadfile_applied checks the document came from the row's ZIP through UploadStoredFile), so
 * the after-saved listeners of the entries run only once their stored files were written, not alongside.
 */
import { ZipRecords } from './zip-records';

const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '44444444-4444-4444-8444-444444444444';
const ZIP = '77777777-7777-4777-8777-777777777777';

function fakeRecords() {
  const order: string[] = [];
  let release!: () => void;
  const storedGate = new Promise<void>((resolve) => (release = resolve));
  const jobs: Promise<unknown>[] = [];
  const records = {
    enabled: true,
    later: jest.fn((_what: string, work: () => Promise<unknown>) => { jobs.push(Promise.resolve().then(work).catch(() => undefined)); }),
    stored: jest.fn(async () => { await storedGate; order.push('stored'); return true; }),
    audit: jest.fn(async () => true),
    afterSaved: jest.fn(async (saved: any) => { order.push(`saved ${saved.cEntryPath}`); }),
  };
  return { records, order, release, settle: () => Promise.all(jobs) };
}

const outcome = { rejected: [], failures: [], progress: () => ({ total: 2, completed: 2, failed: 0, pending: 0 }) };
const entry = (n: number) => ({ nBundledetailid: `doc-${n}`, path: `Tab ${n}/e${n}.pdf`, _zipHash: { bytes: n, sha256: 'a'.repeat(64) } });

describe('ZipRecords: entries saved after their stored files', () => {
  it('the after-saved listeners wait for the stored files of the ZIP', async () => {
    const { records, order, release, settle } = fakeRecords();
    const zip = new ZipRecords(records as any, { nCaseid: CASE, nUPid: UP, nUDid: ZIP, nUserid: 'owner' });
    zip.entrySaved(entry(1), `doc/case${CASE}/e1.pdf`, 'N');
    zip.entrySaved(entry(2), `doc/case${CASE}/e2.pdf`, 'N');
    zip.finish(outcome as any);
    await new Promise((r) => setTimeout(r, 20));
    expect(records.afterSaved).not.toHaveBeenCalled();
    release();
    await settle();
    await new Promise((r) => setTimeout(r, 0));
    expect(order).toEqual(['stored', 'saved Tab 1/e1.pdf', 'saved Tab 2/e2.pdf']);
  });

  it('a failed stored write does not stop the listeners', async () => {
    const { records, release, settle } = fakeRecords();
    records.stored.mockRejectedValueOnce(new Error('down'));
    const zip = new ZipRecords(records as any, { nCaseid: CASE, nUPid: UP, nUDid: ZIP, nUserid: 'owner' });
    zip.entrySaved(entry(1), `doc/case${CASE}/e1.pdf`, 'N');
    zip.finish(outcome as any);
    release();
    await settle();
    await new Promise((r) => setTimeout(r, 0));
    expect(records.afterSaved).toHaveBeenCalledTimes(1);
  });
});
