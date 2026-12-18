import * as fs from 'fs/promises';
import { UnzipProcessor } from './unzip.processor';
import { ZipService } from '../services/zip/zip.service';

jest.mock('fs/promises', () => ({ unlink: jest.fn().mockResolvedValue(undefined) }));

/*
 * ZIP files with the name of a document already in that folder (owner decision 2026-12-17 "Follow the setting").
 * et_upload_unzip_extractation (2026-12-17e) answers one row per file: a saved row, a row 'kept' beside a same-named
 * document (a new document), or a row 'skipped' (no document, no path). The unpacking writes nothing for a skipped
 * row, and the report tells the page how many were skipped and kept.
 */

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const DOC_A = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const DOC_B = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';

describe('ZIP unpacking with same-named files', () => {
  let processor: UnzipProcessor;
  let fileInfo: any;
  let utility: any;
  let mover: any;
  let moved: any[];
  let job: any;

  const rows = () => [
    { nBundledetailid: DOC_A, path: 'New.pdf', name: 'New.pdf', cSavepath: `doc/case${CASE}/dc_a.pdf`, cDuplicate: null },
    { nBundledetailid: DOC_B, path: 'Kept.pdf', name: 'Kept.pdf', cSavepath: `doc/case${CASE}/dc_b.pdf`, cDuplicate: 'kept' },
    { nBundledetailid: null, path: 'Tab 1/Skipped.pdf', name: 'Skipped.pdf', cSavepath: null, cDuplicate: 'skipped' },
  ];

  beforeEach(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    moved = [];
    const detail = { nJobid: 'job-1', nCaseid: CASE, cPath: `doc/case${CASE}/file_1.zip`,
      nUserid: 'owner', identifier: 'zip-1', converttype: 'N' };
    fileInfo = {
      getJobDetail: jest.fn(async () => ({ ...detail })),
      saveBundle: jest.fn(async () => rows()),
      finalUpdate: jest.fn(async () => ({ msg: 1 })), jobFailed: jest.fn(),
      validateZipExtraction: jest.fn().mockResolvedValue(true),
    };
    fileInfo.saveBundleWithCheckpoint = jest.fn(async (d: any, entries: any[], checkpoint: any) => {
      const r = await fileInfo.saveBundle(d, entries);
      await checkpoint(r);
      return r;
    });
    const config = { get: (key: string) => key === 'ASSETS' ? './assets/' : undefined };
    const logs = { info: jest.fn(), error: jest.fn() };
    utility = { emit: jest.fn() };
    mover = { MovingToS3: jest.fn(async (_d: any, _t: any, item: any) => { moved.push(item.path); return true; }) };
    const moduleRef = { create: jest.fn(async () => {
      const zip = new ZipService(config as any, {} as any, fileInfo, utility, logs as any,
        {} as any, {} as any, {} as any, {} as any, mover);
      zip.zipFile = { close: jest.fn() };
      jest.spyOn(zip, 'openZipFile').mockResolvedValue(true);
      jest.spyOn(zip, 'readFiles').mockResolvedValue(rows().map(r => ({ path: r.path, entry: {} })));
      jest.spyOn(zip, 'formateData').mockImplementation(async () => {
        zip.result = [{ id: 'generated-plan-id' }];
        return zip.result;
      });
      jest.spyOn(zip, 'movefiles').mockResolvedValue(true);
      return zip;
    }) };
    processor = new UnzipProcessor(fileInfo, utility, moduleRef as any, logs as any, config as any);
    job = { data: { nJobid: 'job-1', nUPid: 'upload-1', nUDid: 'detail-1', identifier: 'zip-1' },
      opts: { attempts: 3 }, attemptsMade: 0,
      update: jest.fn(async (data: any) => { job.data = JSON.parse(JSON.stringify(data)); }),
    };
    (fs.unlink as jest.Mock).mockClear();
  });

  afterEach(() => jest.restoreAllMocks());

  const finalReport = () => utility.emit.mock.calls.map((c: any[]) => c[0])
    .filter((e: any) => e.event === 'ZIP-REPORT' && 'failures' in e.data).pop()?.data;

  it('a skipped file is not unpacked; the saved and kept ones are; the ZIP completes', async () => {
    await processor.handleUnzip(job);
    expect(moved.sort()).toEqual(['Kept.pdf', 'New.pdf']);
    expect(utility.emit).toHaveBeenCalledWith(expect.objectContaining({ event: 'ZIP-COMPLETE' }));
    const sent = JSON.parse(fileInfo.finalUpdate.mock.calls.at(-1)[0].jFiles);
    expect(sent.map((f: any) => f.nBundledetailid).sort()).toEqual([DOC_A, DOC_B].sort());
  });

  it('the final report counts the skipped and kept files (skipped ones count as done, not failed) and lists the skipped', async () => {
    await processor.handleUnzip(job);
    expect(finalReport()).toMatchObject({ totalTasks: 3, completedTasks: 3, failedTasks: 0, skippedTasks: 1, keptTasks: 1,
      skipped: [{ path: 'Tab 1/Skipped.pdf' }] });
  });

  it('the upload setting reaches the procedure: skip when the unpacking job says skip', async () => {
    job.data.cDuplicates = 'skip';
    await processor.handleUnzip(job);
    expect(fileInfo.saveBundle.mock.calls[0][0]).toMatchObject({ cDuplicates: 'skip' });
  });

  it.each([[undefined], ['keep'], ['replace']])('unpacking job cDuplicates %p: the procedure is told keep', async (v) => {
    job.data.cDuplicates = v;
    await processor.handleUnzip(job);
    expect(fileInfo.saveBundle.mock.calls[0][0]).toMatchObject({ cDuplicates: 'keep' });
  });

  it('a ZIP whose every file was skipped completes with nothing unpacked', async () => {
    fileInfo.saveBundle.mockResolvedValue([rows()[2]]);
    await processor.handleUnzip(job);
    expect(moved).toEqual([]);
    expect(utility.emit).toHaveBeenCalledWith(expect.objectContaining({ event: 'ZIP-COMPLETE' }));
    expect(finalReport()).toMatchObject({ totalTasks: 1, completedTasks: 1, failedTasks: 0, skippedTasks: 1, keptTasks: 0 });
  });
});
