import * as crypto from 'crypto';
import * as fs from 'fs';
import * as path from 'path';
import { UnzipProcessor } from './unzip.processor';
import { ZipService } from '../services/zip/zip.service';
import { buildZip, FixtureEntry, makeAssets, removeAssets } from '../services/zip/zip-fixture-spec';

/**
 * Upload records 2026-12-17 in the unzip job (migrations 17a / 17b; PLAN 5, 9 G4), behind UPLOAD_RECORDS_ENABLED:
 *  - off (or no records service): unpacking, storage calls and events exactly as before; nothing recorded;
 *  - on: every entry saved is recorded as a stored file (role 'zipentry') with its size and the SHA-256 computed while it
 *    was written (no second read), audited ('uploaded', step 'saved', its path inside the ZIP) and handed to the
 *    after-saved listeners (load file); entries refused are audited ('skipped' with their code), and the ZIP's outcome
 *    ('uploaded', step 'unpacked', with counts);
 *  - on: a ZIP whose unpacking was cancelled (Cancel remaining upload) does not start, or stops at its next entry;
 *    the entries already saved stay; the page is told (ZIP-FAILED, code UPLOAD_CANCELLED).
 * Real ZIP files on disk and the real ZipService; database, storage and socket are stand-ins.
 */

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ZIP_PATH = `doc/case${CASE}/file_1.zip`;
const sha = (data: Buffer | string) => crypto.createHash('sha256').update(data).digest('hex');

function fakeRecords(enabled: boolean, cancelled: () => boolean = () => false) {
  const jobs: Promise<unknown>[] = [];
  return {
    enabled,
    later: jest.fn((_what: string, work: () => Promise<unknown>) => { if (enabled) jobs.push(work()); }),
    audit: jest.fn(async (..._args: any[]) => true),
    stored: jest.fn(async (..._args: any[]) => true),
    afterSaved: jest.fn(async (..._args: any[]) => undefined),
    unpackCancelled: jest.fn(async (..._args: any[]) => cancelled()),
    warn: jest.fn(),
    flush: async () => { await Promise.all(jobs); },
  };
}

describe('Unzip job: upload records', () => {
  let assets: string;
  let processor: UnzipProcessor;
  let fileInfo: any;
  let utility: { emit: jest.Mock };
  let mover: { MovingToS3: jest.Mock };
  let zip: ZipService;
  let job: any;
  let afterRead: ((zip: ZipService) => void) | null;

  const event = (name: string) => utility.emit.mock.calls.map((c) => c[0]).filter((e) => e.event === name);
  const writeZip = (entries: FixtureEntry[]) => fs.writeFileSync(path.join(assets, ZIP_PATH), buildZip(entries));

  function build(records?: ReturnType<typeof fakeRecords>) {
    const detail = { nJobid: 'job-1', nCaseid: CASE, cPath: ZIP_PATH, nUserid: 'owner', identifier: 'zip-1', converttype: 'N' };
    fileInfo = {
      getJobDetail: jest.fn(async () => ({ ...detail })),
      saveBundle: jest.fn(async (_detail: any, plan: any[]) => plan.filter((p) => !p.isFolder).map((p, i) => ({
        nBundledetailid: `doc-${i + 1}`, path: p.path, name: p.name,
        cSavepath: `doc/case${CASE}/dc_${i + 1}.${String(p.name).split('.').pop().toLowerCase()}`,
      }))),
      finalUpdate: jest.fn(async () => ({ msg: 1 })),
      jobFailed: jest.fn(async () => ({ msg: 1 })),
      validateZipExtraction: jest.fn().mockResolvedValue(true),
    };
    fileInfo.saveBundleWithCheckpoint = jest.fn(async (d: any, plan: any[], checkpoint: any) => {
      const rows = await fileInfo.saveBundle(d, plan);
      await checkpoint(rows);
      return rows;
    });
    const config = { get: (key: string) => (key === 'ASSETS' ? assets : undefined) };
    const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
    utility = { emit: jest.fn() };
    mover = { MovingToS3: jest.fn().mockResolvedValue(true) };
    const moduleRef = { create: jest.fn(async () => {
      zip = new ZipService(config as any, {} as any, fileInfo, utility as any, logs as any,
        {} as any, {} as any, {} as any, {} as any, mover as any, ...(records ? [records as any] : []));
      const readFiles = zip.readFiles.bind(zip);
      jest.spyOn(zip, 'readFiles').mockImplementation(async (...args: any[]) => {
        const files = await readFiles(...args);
        afterRead?.(zip);
        return files;
      });
      return zip;
    }) };
    processor = new UnzipProcessor(fileInfo, utility as any, moduleRef as any, logs as any, config as any,
      undefined /* Admin > Processes runs */, ...(records ? [records as any] : []));
    job = { data: { nJobid: 'job-1', nUPid: 'upload-1', nUDid: 'detail-1', identifier: 'zip-1' },
      opts: { attempts: 3 }, attemptsMade: 0,
      update: jest.fn(async (data: any) => { job.data = JSON.parse(JSON.stringify(data)); }) };
  }

  beforeEach(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    assets = makeAssets(CASE);
    afterRead = null;
  });
  afterEach(() => {
    try { zip?.zipFile?.close(); } catch (_) { /* closed */ }
    zip?.clearLogAction();
    removeAssets(assets);
    jest.restoreAllMocks();
  });

  const A = crypto.randomBytes(700);
  const B = Buffer.from('second entry, stored without compression');

  for (const [label, make] of [['no records service', () => undefined], ['records off', () => fakeRecords(false)]] as const) {
    it(`${label}: unpacks exactly as before, records nothing`, async () => {
      const records = make();
      build(records as any);
      writeZip([{ name: 'a.pdf', data: A }, { name: 'b.txt', data: B, method: 0 }]);
      await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
      expect(mover.MovingToS3).toHaveBeenCalledTimes(2);
      expect(event('ZIP-COMPLETE')).toHaveLength(1);
      if (records) {
        expect(records.later).not.toHaveBeenCalled();
        expect(records.unpackCancelled).not.toHaveBeenCalled();
      }
    });
  }

  it('on: each saved entry is recorded with the size and SHA-256 computed while it was written; refused entries and the outcome are audited', async () => {
    const records = fakeRecords(true);
    build(records);
    writeZip([{ name: 'a.pdf', data: A }, { name: 'b.txt', data: B, method: 0 }, { name: '../escape.pdf', data: 'x' }]);
    await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
    await records.flush();
    const ref = { nCaseid: CASE, nUPid: 'upload-1' };
    const stored = records.stored.mock.calls.flatMap((c) => c[1]).sort((x: any, y: any) => x.cPath.localeCompare(y.cPath));
    expect(stored).toEqual([
      { nUDid: 'detail-1', nBundledetailid: 'doc-1', cRole: 'zipentry', cPath: `doc/case${CASE}/dc_1.pdf`, nBytes: A.length, cSha256: sha(A) },
      { nUDid: 'detail-1', nBundledetailid: 'doc-2', cRole: 'zipentry', cPath: `doc/case${CASE}/dc_2.txt`, nBytes: B.length, cSha256: sha(B) },
    ]);
    expect(records.stored.mock.calls.every((c) => JSON.stringify(c[0]) === JSON.stringify(ref))).toBe(true);
    const events = records.audit.mock.calls.flatMap((c) => c[1]);
    expect(events).toEqual(expect.arrayContaining([
      { cAction: 'uploaded', nUDid: 'detail-1', nBundledetailid: 'doc-1', jDetails: { step: 'saved', cPath: `doc/case${CASE}/dc_1.pdf`, cEntryPath: 'a.pdf' } },
      { cAction: 'uploaded', nUDid: 'detail-1', nBundledetailid: 'doc-2', jDetails: { step: 'saved', cPath: `doc/case${CASE}/dc_2.txt`, cEntryPath: 'b.txt' } },
      { cAction: 'skipped', nUDid: 'detail-1', jDetails: expect.objectContaining({ step: 'zip_entry', cEntryPath: '../escape.pdf', code: expect.any(String) }) },
      { cAction: 'uploaded', nUDid: 'detail-1', jDetails: { step: 'unpacked', nJobid: 'job-1', nTotal: 3, nSaved: 2, nFailed: 1, nRefused: 1 } },
    ]));
    expect(records.audit.mock.calls.every((c) => c[2].cSource === 'upload-app' && c[2].nMasterid === 'owner')).toBe(true);
    expect(records.afterSaved).toHaveBeenCalledWith({ ...ref, nUDid: 'detail-1', nBundledetailid: 'doc-1', nMasterid: 'owner', cPath: `doc/case${CASE}/dc_1.pdf`, cEntryPath: 'a.pdf' });
    expect(records.afterSaved).toHaveBeenCalledTimes(2);
  });

  it('on: a ZIP whose unpacking was cancelled does not start; the page is told', async () => {
    const records = fakeRecords(true, () => true);
    build(records);
    writeZip([{ name: 'a.pdf', data: A }]);
    await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
    expect(records.unpackCancelled).toHaveBeenCalledWith('detail-1');
    expect(mover.MovingToS3).not.toHaveBeenCalled();
    expect(fileInfo.jobFailed).toHaveBeenCalledWith('job-1');
    expect(event('ZIP-FAILED')).toEqual([{ event: 'ZIP-FAILED', data: expect.objectContaining({ code: 'UPLOAD_CANCELLED', saved: 0 }) }]);
    expect(event('ZIP-COMPLETE')).toEqual([]);
  });

  it('on: a job that fails after entries were stored still records those entries (Bull may retry it)', async () => {
    const records = fakeRecords(true);
    build(records);
    fileInfo.finalUpdate.mockRejectedValue(new Error('database down'));
    writeZip([{ name: 'a.bin', data: A }, { name: 'b.txt', data: B, method: 0 }]);
    await expect(processor.handleUnzip(job)).rejects.toThrow();
    await records.flush();
    expect(mover.MovingToS3).toHaveBeenCalledTimes(2);
    const stored = records.stored.mock.calls.flatMap((c) => c[1]);
    expect(stored.map((f: any) => [f.cRole, f.cSha256]).sort()).toEqual([['zipentry', sha(A)], ['zipentry', sha(B)]].sort());
  });

  it('on: cancelled while unpacking, it stops at its next entry; the entries saved stay', async () => {
    let checks = 0;
    const records = fakeRecords(true, () => ++checks > 2); // not at the start, not at entry 1; yes from entry 2
    build(records);
    afterRead = (z: any) => { z.cancelCheckEveryMs = 0; };
    writeZip(Array.from({ length: 6 }, (_, i) => ({ name: `e${i}.txt`, data: `entry ${i}`, method: 0 })));
    await expect(processor.handleUnzip(job)).resolves.toBeUndefined();
    await records.flush();
    expect(mover.MovingToS3.mock.calls.length).toBeGreaterThanOrEqual(1);
    expect(mover.MovingToS3.mock.calls.length).toBeLessThan(6);
    expect(fileInfo.jobFailed).toHaveBeenCalledWith('job-1');
    const failed = event('ZIP-FAILED');
    expect(failed).toEqual([{ event: 'ZIP-FAILED', data: expect.objectContaining({ code: 'UPLOAD_CANCELLED', saved: mover.MovingToS3.mock.calls.length }) }]);
    expect(records.stored.mock.calls.flatMap((c) => c[1])).toHaveLength(mover.MovingToS3.mock.calls.length);
  });
});
