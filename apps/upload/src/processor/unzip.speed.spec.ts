import * as fs from 'fs/promises';
import { UnzipProcessor } from './unzip.processor';
import { ZipService } from '../services/zip/zip.service';

jest.mock('fs/promises', () => ({ unlink: jest.fn().mockResolvedValue(undefined) }));

/**
 * BT-2 (big tests 2026-12-18): after every entry the whole entry list was copied and written to Redis (job.update),
 * two to three times per entry, so unpacking slowed as the ZIP grew (about 7 files/s at 20,000, 2.5/s at 50,000).
 * Each entry's progress is now its own small write; the whole list is written once, when the documents are created.
 */
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const idOf = (i: number) => `${String(i).padStart(8, '0')}-bbbb-4bbb-8bbb-bbbbbbbbbbbb`;

function fakeRedis() {
  const hashes = new Map<string, Map<string, string>>();
  return {
    hashes,
    hset: jest.fn(async (key: string, field: string, value: string) => {
      if (!hashes.has(key)) hashes.set(key, new Map());
      hashes.get(key)!.set(field, value);
      return 1;
    }),
    hgetall: jest.fn(async (key: string) => Object.fromEntries(hashes.get(key) ?? [])),
    expire: jest.fn(async () => 1),
    del: jest.fn(async (key: string) => (hashes.delete(key) ? 1 : 0)),
  };
}

describe('ZIP unpacking saves progress per entry (BT-2)', () => {
  let processor: UnzipProcessor;
  let fileInfo: any;
  let mover: any;
  let redis: ReturnType<typeof fakeRedis>;
  let job: any;
  let count: number;
  const KEY = 'bull:unzip-process:7:zip-entries';

  function setup(n: number) {
    count = n;
    const detail = { nJobid: 'job-1', nCaseid: CASE, cPath: `doc/case${CASE}/file_1.zip`,
      nUserid: 'owner', identifier: 'zip-1', converttype: 'N' };
    fileInfo = {
      getJobDetail: jest.fn(async () => ({ ...detail })),
      saveBundle: jest.fn(async () => Array.from({ length: count }, (_, i) => ({
        nBundledetailid: idOf(i), path: `f${i}.pdf`, cSavepath: `doc/case${CASE}/dc_${i}.pdf` }))),
      finalUpdate: jest.fn(async () => ({ msg: 1 })), jobFailed: jest.fn(),
      validateZipExtraction: jest.fn().mockResolvedValue(true),
    };
    fileInfo.saveBundleWithCheckpoint = jest.fn(async (d: any, entries: any[], checkpoint: any) => {
      const rows = await fileInfo.saveBundle(d, entries);
      await checkpoint(rows);
      return rows;
    });
    const config = { get: (key: string) => key === 'ASSETS' ? './assets/' : undefined };
    const logs = { info: jest.fn(), error: jest.fn() };
    const utility: any = { emit: jest.fn() };
    // As the real MovingToS3: saves the entry's resolved state before its copy.
    mover = { MovingToS3: jest.fn(async (_d: any, _c: any, item: any, _f: any, _n: any, _new: any, checkpoint: any) => {
      if (checkpoint) await checkpoint(item);
      return true;
    }) };
    const moduleRef = { create: jest.fn(async () => {
      const zip = new ZipService(config as any, {} as any, fileInfo, utility, logs as any,
        {} as any, {} as any, {} as any, {} as any, mover);
      zip.zipFile = { close: jest.fn() };
      jest.spyOn(zip, 'openZipFile').mockResolvedValue(true);
      jest.spyOn(zip, 'readFiles').mockResolvedValue(Array.from({ length: count }, (_, i) => ({ path: `f${i}.pdf`, entry: {} })));
      jest.spyOn(zip, 'formateData').mockImplementation(async () => {
        zip.result = Array.from({ length: count }, (_, i) => ({ id: `plan-${i}` }));
        return zip.result;
      });
      jest.spyOn(zip, 'movefiles').mockResolvedValue(true);
      return zip;
    }) };
    processor = new UnzipProcessor(fileInfo, utility as any, moduleRef as any, logs as any, config as any);
    redis = fakeRedis();
    job = { id: 7, data: { nJobid: 'job-1', nUPid: 'upload-1', nUDid: 'detail-1', identifier: 'zip-1' },
      opts: { attempts: 3 }, attemptsMade: 0,
      queue: { client: redis, toKey: (id: string) => `bull:unzip-process:${id}` },
      update: jest.fn(async (data: any) => { job.data = JSON.parse(JSON.stringify(data)); }),
    };
    (fs.unlink as jest.Mock).mockClear();
  }

  beforeEach(() => jest.spyOn(console, 'log').mockImplementation(() => undefined));
  afterEach(() => jest.restoreAllMocks());

  it('writes the whole entry list once, not after every entry', async () => {
    setup(500);
    await processor.handleUnzip(job);
    expect(mover.MovingToS3).toHaveBeenCalledTimes(500);
    expect(job.update).toHaveBeenCalledTimes(1);
  });

  it('saves each entry\'s progress as a small write of that entry only', async () => {
    setup(300);
    await processor.handleUnzip(job);
    const writes = redis.hset.mock.calls.filter(call => call[0] === KEY);
    expect(writes.length).toBeGreaterThanOrEqual(300);
    for (const [, field, value] of writes) {
      expect(value.length).toBeLessThan(4096);
      expect(JSON.parse(value).nBundledetailid).toBe(field);
    }
  });

  it('removes the per-entry progress once the ZIP is finished', async () => {
    setup(3);
    await processor.handleUnzip(job);
    expect(redis.del).toHaveBeenLastCalledWith(KEY);
    expect(redis.hashes.has(KEY)).toBe(false);
  });

  it('starts a new unpack with no progress left from an earlier try', async () => {
    setup(2);
    redis.hashes.set(KEY, new Map([['stale', '{}']]));
    let keyAtCreate: boolean | undefined;
    fileInfo.saveBundle.mockImplementationOnce(async () => {
      keyAtCreate = redis.hashes.has(KEY);
      return [0, 1].map(i => ({ nBundledetailid: idOf(i), path: `f${i}.pdf`, cSavepath: `doc/case${CASE}/dc_${i}.pdf` }));
    });
    await processor.handleUnzip(job);
    expect(keyAtCreate).toBe(false);
  });

  it('after a stop, resumes from the saved entries: only the unfinished ones are stored again', async () => {
    setup(5);
    // The 4th entry's storage fails: Bull will try the job again.
    mover.MovingToS3.mockImplementation(async (_d: any, _c: any, item: any, _f: any, _n: any, _new: any, checkpoint: any) => {
      if (checkpoint) await checkpoint(item);
      return item.nBundledetailid !== idOf(3);
    });
    await expect(processor.handleUnzip(job)).rejects.toThrow();
    const firstTry = mover.MovingToS3.mock.calls.length;
    expect(firstTry).toBe(5);
    // The job's whole-list snapshot has no entry marked done; the per-entry progress has four.
    expect(job.data.zipExtraction.items.filter((i: any) => i._zipComplete)).toHaveLength(0);

    mover.MovingToS3.mockClear();
    mover.MovingToS3.mockImplementation(async (_d: any, _c: any, item: any, _f: any, _n: any, _new: any, checkpoint: any) => {
      if (checkpoint) await checkpoint(item);
      return true;
    });
    job.attemptsMade = 1;
    let doneAtCheck = -1;
    fileInfo.validateZipExtraction.mockImplementationOnce(async (_d: any, items: any[]) => {
      doneAtCheck = items.filter(i => i._zipComplete).length;
      return true;
    });
    await processor.handleUnzip(job);
    expect(fileInfo.saveBundle).toHaveBeenCalledTimes(1);
    expect(mover.MovingToS3.mock.calls.map((c: any[]) => c[2].nBundledetailid)).toEqual([idOf(3)]);
    // The resume check saw the newer per-entry progress.
    expect(doneAtCheck).toBe(4);
  });

  it('keeps the whole-list save for a job without a queue client', async () => {
    setup(3);
    delete job.queue;
    await processor.handleUnzip(job);
    expect(mover.MovingToS3).toHaveBeenCalledTimes(3);
    expect(job.update.mock.calls.length).toBeGreaterThan(3);
    expect(job.data.zipExtraction.items.every((i: any) => i._zipComplete)).toBe(true);
  });

  it('fails the entry (and the try) when its progress cannot be saved, as before', async () => {
    setup(2);
    redis.hset.mockRejectedValue(new Error('Redis down'));
    await expect(processor.handleUnzip(job)).rejects.toThrow();
    expect(fs.unlink).not.toHaveBeenCalled();
  });
});
