import { Test } from '@nestjs/testing';
import { ConfigService } from '@nestjs/config';
import { FileSizeService } from './file-size.service';
import { FilePartService } from '../file-part/file-part.service';

// Real AWS SDK shapes for body-less HEAD answers: name is the status text, message "UnknownError".
const err503 = () => Object.assign(new Error('UnknownError'), { name: '503', $metadata: { httpStatusCode: 503 } });
const err403 = () => Object.assign(new Error('UnknownError'), { name: '403', $metadata: { httpStatusCode: 403 } });
const err404 = () => Object.assign(new Error('NotFound'), { name: 'NotFound', $metadata: { httpStatusCode: 404 } });
const file = (p: string) => ({ nBundledetailid: p, cPath: p, cFilename: p, foldername: 'f', cBatchType: 'S' as const });
const files = (n: number) => Array.from({ length: n }, (_, i) => file(`doc/${i}.pdf`));
const later = <T>(ms: number, fn: () => T) => new Promise<T>((resolve, reject) => setTimeout(() => {
  try { resolve(fn()); } catch (e) { reject(e); }
}, ms));

/** Runs a promise to the end on fake time; returns its value or error and the virtual ms it took. */
async function settle<T>(p: Promise<T>, maxMs = 15 * 60_000) {
  const t0 = Date.now();
  let done = false;
  let value: T | undefined;
  let error: any;
  p.then(v => { value = v; done = true; }, e => { error = e; done = true; });
  while (!done && Date.now() - t0 < maxMs) await jest.advanceTimersByTimeAsync(50);
  if (!done) throw new Error(`still running after ${maxMs} ms of fake time`);
  return { value, error, elapsed: Date.now() - t0 };
}

describe('FileSizeService', () => {
  let service: FileSizeService;
  let send: jest.SpyInstance;
  let starts: Array<{ t: number; key: string }>;

  const build = async (cfg: Record<string, string> = {}) => {
    const moduleRef = await Test.createTestingModule({
      providers: [
        FileSizeService,
        { provide: ConfigService, useValue: { get: (k: string) => cfg[k] } },
        { provide: FilePartService, useValue: {} },
      ],
    }).compile();
    const svc = moduleRef.get(FileSizeService);
    starts = [];
    send = jest.spyOn((svc as any).s3, 'send');
    return svc;
  };
  /** Each request takes `ms` of fake time and is answered by `answer(key, startedAt)`. */
  const answer = (fn: (key: string, t: number) => any, ms = 10) =>
    send.mockImplementation((cmd: any) => {
      const key = cmd.input.Key;
      const t = Date.now();
      starts.push({ t, key });
      return later(ms, () => {
        const out = fn(key, t);
        if (out instanceof Error) throw out;
        return out;
      });
    });

  beforeEach(async () => {
    jest.useFakeTimers({ now: 1_000_000 });
    service = await build();
  });
  afterEach(() => jest.useRealTimers());

  it('retries a 503 and then returns the size', async () => {
    let n = 0;
    answer(() => (++n <= 2 ? err503() : { ContentLength: 1234 }));
    const { value } = await settle(service.getFileSizes([file('doc/a.pdf')]));
    expect(value![0]).toMatchObject({ size: 1234, isExists: true });
    expect(send).toHaveBeenCalledTimes(3);
  });

  it('404 is not retried and stays non-fatal', async () => {
    answer(() => err404());
    const { value } = await settle(service.getFileSizes([file('doc/gone.pdf')]));
    expect(value![0]).toMatchObject({ size: 0, isExists: false });
    expect(send).toHaveBeenCalledTimes(1);
  });

  it('403 fails at once', async () => {
    answer(() => err403());
    const { error } = await settle(service.getFileSizes([file('doc/x.pdf')]));
    expect(error.$metadata.httpStatusCode).toBe(403);
    expect(send).toHaveBeenCalledTimes(1);
  });

  it('sustained 503: keeps trying for 60 s, then fails with a clear message', async () => {
    answer(() => err503());
    const { error, elapsed } = await settle(service.getFileSizes(files(30)));
    expect(error.message).toMatch(/^Storage busy: Spaces kept refusing size checks for \d+ s \(HTTP 503, last file "doc\/\d+\.pdf"\)$/);
    expect(elapsed).toBeGreaterThanOrEqual(60_000);
    expect(elapsed).toBeLessThan(75_000);
  });

  it('after a 503 no new request starts until the shared pause ends', async () => {
    let first = true;
    let t503 = 0;
    answer(() => {
      if (first) { first = false; t503 = Date.now(); return err503(); }
      return { ContentLength: 1 };
    });
    await settle(service.getFileSizes(files(40)));
    expect(t503).toBeGreaterThan(0);
    expect(starts.filter(s => s.t > t503 && s.t < t503 + 250)).toEqual([]);
  });

  it('throttling that clears within the budget: the job completes', async () => {
    const t0 = Date.now();
    answer((_k, t) => (t - t0 < 8_000 ? err503() : { ContentLength: 7 }));
    const { value, error } = await settle(service.getFileSizes(files(200)));
    expect(error).toBeUndefined();
    expect(value).toHaveLength(200);
    expect(value!.every(f => f.size === 7 && f.isExists)).toBe(true);
  });

  it('never starts more than S3_SIZE_MAX_PER_SECOND requests in any second', async () => {
    service = await build({ S3_SIZE_MAX_PER_SECOND: '50' });
    answer(() => ({ ContentLength: 1 }), 5);
    await settle(service.getFileSizes(files(200)));
    const ts = starts.map(s => s.t).sort((a, b) => a - b);
    let peak = 0;
    for (const t of ts) peak = Math.max(peak, ts.filter(s => s >= t && s < t + 1000).length);
    expect(peak).toBeLessThanOrEqual(50);
  });

  it('defaults: 10 at a time, at most 300 per second', () => {
    expect(service.concurrency).toBe(10);
    expect(service.maxPerSecond).toBe(300);
  });

  it('one file that keeps getting 503 while others succeed fails after 20 attempts', async () => {
    // Enough good files that others are still being answered while this one fails 20 times.
    service = await build({ S3_SIZE_MAX_PER_SECOND: '800' });
    answer(key => (key === 'doc/bad.pdf' ? err503() : { ContentLength: 1 }));
    const { error } = await settle(service.getFileSizes([file('doc/bad.pdf'), ...files(8000)]));
    expect(error.message).toBe('Storage busy: could not read size of "doc/bad.pdf" after 20 attempts (HTTP 503)');
    expect(starts.filter(s => s.key === 'doc/bad.pdf')).toHaveLength(20);
  });

  it('no storage request after the job has failed', async () => {
    answer(() => err503());
    await settle(service.getFileSizes(files(30)));
    const sent = send.mock.calls.length;
    await jest.advanceTimersByTimeAsync(120_000);
    expect(send.mock.calls.length).toBe(sent);
  });

  it('after a 403 no new request starts', async () => {
    service = await build({ S3_SIZE_CONCURRENCY: '1' });
    answer(key => (key === 'doc/0.pdf' ? err403() : { ContentLength: 1 }));
    await settle(service.getFileSizes(files(3)));
    await jest.advanceTimersByTimeAsync(10_000);
    expect(send).toHaveBeenCalledTimes(1);
  });

  it('never has more than S3_SIZE_CONCURRENCY requests in flight', async () => {
    service = await build({ S3_SIZE_CONCURRENCY: '3' });
    let inFlight = 0;
    let peak = 0;
    send.mockImplementation(() => {
      inFlight++;
      peak = Math.max(peak, inFlight);
      return later(20, () => { inFlight--; return { ContentLength: 1 }; });
    });
    await settle(service.getFileSizes(files(20)));
    expect(peak).toBe(3);
  });

  it('a missing ContentLength counts as size 0, not a crash', async () => {
    answer(() => ({}));
    const { value } = await settle(service.getFileSizes([file('doc/empty.pdf')]));
    expect(value![0]).toMatchObject({ size: 0, isExists: true });
  });
});
