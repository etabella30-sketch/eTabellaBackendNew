import { UnzipProcessor } from './unzip.processor';
import { ZipService } from '../services/zip/zip.service';

jest.mock('fs/promises', () => ({ unlink: jest.fn().mockResolvedValue(undefined) }));

/**
 * Owner decision D5 (2026-12-18): the OCR of the files inside a ZIP.
 *
 * | Scenario                                        | Expected                                            |
 * | Fresh ZIP upload                                | the current OCR selection                           |
 * | Repeat ZIP upload (the same ZIP again, later)   | the current OCR selection                           |
 * | Resume an interrupted upload                    | the original selection                              |
 * | Retry failed processing                         | the original selection, unless explicitly changed   |
 *
 * The selection is OCR on/off (bIsocr) and its quality (cOcrquality). The page sends both in complete-upload and the
 * merge puts them in the unpacking job. The quality was read from the job, but on/off from the JobMaster row:
 * et_upload_unzip (sp-audit/sp/public/et_upload_unzip.sql) REUSES the row of a ZIP joined into a path that already has
 * one in the case, and updates only its status and upload file, never bIsocr. Such a repeat ZIP kept the earlier
 * upload's OCR on/off. The job, written once when the ZIP was accepted, now decides both; the row is used only for a
 * job queued by an older server, which names no choice.
 */

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const DOCUMENT = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

describe('OCR of the files inside a ZIP follows the upload that sent it (owner decision D5)', () => {
  let processor: UnzipProcessor;
  let fileInfo: any;
  let mover: { MovingToS3: jest.Mock };
  /** The JobMaster row et_upload_getjobdetail answers: its bIsocr is what the first upload of that path asked for. */
  let row: Record<string, unknown>;
  /** What each entry was stored and OCR'd with. */
  let seen: { bIsocr: unknown; cOcrquality: unknown }[];

  const unpackingJob = (choice: Record<string, unknown>) => {
    const job: any = {
      data: { nJobid: 'job-1', nUPid: 'upload-2', nUDid: 'detail-2', identifier: 'zip-2', ...choice },
      opts: { attempts: 3 }, attemptsMade: 0,
      update: jest.fn(async (data: any) => { job.data = JSON.parse(JSON.stringify(data)); }),
    };
    return job;
  };

  beforeEach(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    seen = [];
    row = { nJobid: 'job-1', nCaseid: CASE, cPath: `doc/case${CASE}/file_1.ZIP`, nUserid: 'owner', identifier: 'zip-1',
      converttype: 'N', bIsconvert: false, bIsocr: false, nOcrtype: 0 };
    fileInfo = {
      getJobDetail: jest.fn(async () => ({ ...row })),
      saveBundle: jest.fn(async () => [{ nBundledetailid: DOCUMENT, path: 'Report.pdf', cSavepath: `doc/case${CASE}/dc_1.pdf` }]),
      finalUpdate: jest.fn(async () => ({ msg: 1 })), jobFailed: jest.fn(),
      validateZipExtraction: jest.fn().mockResolvedValue(true),
    };
    fileInfo.saveBundleWithCheckpoint = jest.fn(async (detail: any, entries: any[], checkpoint: any) => {
      const rows = await fileInfo.saveBundle(detail, entries);
      await checkpoint(rows);
      return rows;
    });
    const config = { get: (key: string) => key === 'ASSETS' ? './assets/' : undefined };
    const logs = { info: jest.fn(), error: jest.fn() };
    const utility = { emit: jest.fn() };
    mover = { MovingToS3: jest.fn(async (detail: any) => {
      seen.push({ bIsocr: detail.bIsocr, cOcrquality: detail.cOcrquality });
      return true;
    }) };
    const moduleRef = { create: jest.fn(async () => {
      const zip = new ZipService(config as any, {} as any, fileInfo, utility as any, logs as any,
        {} as any, {} as any, {} as any, {} as any, mover as any);
      zip.zipFile = { close: jest.fn() };
      jest.spyOn(zip, 'openZipFile').mockResolvedValue(true);
      jest.spyOn(zip, 'readFiles').mockResolvedValue([{ path: 'Report.pdf', entry: {} }]);
      jest.spyOn(zip, 'formateData').mockImplementation(async () => {
        zip.result = [{ id: 'plan-1' }];
        return zip.result;
      });
      jest.spyOn(zip, 'movefiles').mockResolvedValue(true);
      return zip;
    }) };
    processor = new UnzipProcessor(fileInfo, utility as any, moduleRef as any, logs as any, config as any);
  });

  afterEach(() => jest.restoreAllMocks());

  it('fresh ZIP: the entries take the selection the upload was sent with (OCR on, Quick)', async () => {
    row.bIsocr = true; // jobStart made the row from this upload
    await processor.handleUnzip(unpackingJob({ bIsocr: true, cOcrquality: 'quick' }));
    expect(seen).toEqual([{ bIsocr: true, cOcrquality: 'quick' }]);
  });

  describe('repeat ZIP joined into a path whose JobMaster row an earlier upload made (et_upload_unzip reuses it)', () => {
    it('OCR now off, the earlier upload had it on: the entries are not OCR\'d', async () => {
      row.bIsocr = true;
      await processor.handleUnzip(unpackingJob({ bIsocr: false }));
      expect(seen).toEqual([{ bIsocr: false, cOcrquality: 'standard' }]);
    });

    it('OCR now on with Quick, the earlier upload had it off: the entries are OCR\'d with Quick', async () => {
      row.bIsocr = false;
      await processor.handleUnzip(unpackingJob({ bIsocr: true, cOcrquality: 'quick' }));
      expect(seen).toEqual([{ bIsocr: true, cOcrquality: 'quick' }]);
    });

    it('OCR on both times, earlier Quick and now Standard: the entries are OCR\'d with Standard', async () => {
      row.bIsocr = true;
      await processor.handleUnzip(unpackingJob({ bIsocr: true }));
      expect(seen).toEqual([{ bIsocr: true, cOcrquality: 'standard' }]);
    });
  });

  it('resume: an unpacking job run again after the server stopped part-way keeps its own selection, whatever the row says now', async () => {
    row.bIsocr = true;
    const job = unpackingJob({ bIsocr: true, cOcrquality: 'quick' });
    mover.MovingToS3.mockImplementationOnce(async (detail: any) => {
      seen.push({ bIsocr: detail.bIsocr, cOcrquality: detail.cOcrquality });
      throw new Error('upload server stopped');
    });
    await expect(processor.handleUnzip(job)).rejects.toThrow('upload server stopped');
    // meanwhile another upload joined into the same path: the row now holds its choice
    row.bIsocr = false;
    // a stalled job is run again with the data it was queued with (Bull does not count that as an attempt)
    await processor.handleUnzip(job);
    expect(seen).toEqual([{ bIsocr: true, cOcrquality: 'quick' }, { bIsocr: true, cOcrquality: 'quick' }]);
  });

  it('retry failed processing: Bull\'s next attempt keeps the original selection, whatever the row says now', async () => {
    row.bIsocr = false;
    const job = unpackingJob({ bIsocr: false });
    mover.MovingToS3.mockImplementationOnce(async (detail: any) => {
      seen.push({ bIsocr: detail.bIsocr, cOcrquality: detail.cOcrquality });
      throw new Error('storage copy failed');
    });
    await expect(processor.handleUnzip(job)).rejects.toThrow('storage copy failed');
    row.bIsocr = true;
    job.attemptsMade = 1;
    await processor.handleUnzip(job);
    expect(seen).toEqual([{ bIsocr: false, cOcrquality: 'standard' }, { bIsocr: false, cOcrquality: 'standard' }]);
  });

  it.each([[true], [false]])('a job queued by an older server (it names no OCR on/off): the job row decides, as before (row %p)', async (rowSays) => {
    row.bIsocr = rowSays;
    await processor.handleUnzip(unpackingJob({}));
    expect(seen).toEqual([{ bIsocr: rowSays, cOcrquality: 'standard' }]);
  });

  it('a value that is not true or false in the job is not taken: the job row decides', async () => {
    row.bIsocr = true;
    await processor.handleUnzip(unpackingJob({ bIsocr: 'false' }));
    expect(seen).toEqual([{ bIsocr: true, cOcrquality: 'standard' }]);
  });
});
