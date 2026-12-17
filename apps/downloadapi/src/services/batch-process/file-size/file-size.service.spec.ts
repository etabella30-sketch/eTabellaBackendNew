import { Test } from '@nestjs/testing';
import { ConfigService } from '@nestjs/config';
import { FileSizeService } from './file-size.service';
import { FilePartService } from '../file-part/file-part.service';

const err503 = () =>
  Object.assign(new Error('UnknownError'), { name: 'UnknownError', $metadata: { httpStatusCode: 503 } });
const err403 = () =>
  Object.assign(new Error('Forbidden'), { name: 'Forbidden', $metadata: { httpStatusCode: 403 } });
const err404 = () =>
  Object.assign(new Error('NotFound'), { name: 'NotFound', $metadata: { httpStatusCode: 404 } });
const file = (p: string) => ({ nBundledetailid: p, cPath: p, cFilename: p, foldername: 'f', cBatchType: 'S' as const });
const flush = () => new Promise(resolve => setImmediate(resolve));

describe('FileSizeService', () => {
  let service: FileSizeService;
  let send: jest.SpyInstance;

  const build = async (cfg: Record<string, string> = {}) => {
    const moduleRef = await Test.createTestingModule({
      providers: [
        FileSizeService,
        { provide: ConfigService, useValue: { get: (k: string) => cfg[k] } },
        { provide: FilePartService, useValue: {} },
      ],
    }).compile();
    const svc = moduleRef.get(FileSizeService);
    send = jest.spyOn((svc as any).s3, 'send');
    jest.spyOn(svc as any, 'sleep').mockResolvedValue(undefined);
    return svc;
  };

  beforeEach(async () => {
    service = await build();
  });

  it('retries a 503 and then returns the size', async () => {
    send.mockRejectedValueOnce(err503()).mockRejectedValueOnce(err503()).mockResolvedValueOnce({ ContentLength: 1234 });
    const [f] = await service.getFileSizes([file('doc/a.pdf')]);
    expect(f).toMatchObject({ size: 1234, isExists: true });
    expect(send).toHaveBeenCalledTimes(3);
  });

  it('404 is not retried and stays non-fatal', async () => {
    send.mockRejectedValueOnce(err404());
    const [f] = await service.getFileSizes([file('doc/gone.pdf')]);
    expect(f).toMatchObject({ size: 0, isExists: false });
    expect(send).toHaveBeenCalledTimes(1);
  });

  it('403 fails at once', async () => {
    send.mockRejectedValue(err403());
    await expect(service.getFileSizes([file('doc/x.pdf')])).rejects.toThrow('Forbidden');
    expect(send).toHaveBeenCalledTimes(1);
  });

  it('fails after 6 attempts with a clear storage-busy message', async () => {
    send.mockRejectedValue(err503());
    await expect(service.getFileSizes([file('doc/b.pdf')])).rejects.toThrow(
      'Storage busy: could not read size of "doc/b.pdf" after 6 attempts (HTTP 503)',
    );
    expect(send).toHaveBeenCalledTimes(6);
  });

  it('starts no new size requests after a final failure', async () => {
    service = await build({ S3_SIZE_CONCURRENCY: '1' });
    send.mockRejectedValueOnce(err403()).mockResolvedValue({ ContentLength: 1 });
    await expect(service.getFileSizes([file('a'), file('b'), file('c')])).rejects.toThrow();
    await flush();
    await flush();
    expect(send).toHaveBeenCalledTimes(1);
  });

  it('never has more than S3_SIZE_CONCURRENCY requests in flight', async () => {
    service = await build({ S3_SIZE_CONCURRENCY: '3' });
    let inFlight = 0;
    let peak = 0;
    send.mockImplementation(async () => {
      inFlight++;
      peak = Math.max(peak, inFlight);
      await flush();
      inFlight--;
      return { ContentLength: 1 };
    });
    await service.getFileSizes(Array.from({ length: 20 }, (_, i) => file(`doc/${i}.pdf`)));
    expect(peak).toBe(3);
  });

  it('defaults to 10 when the setting is missing', () => {
    expect(service.concurrency).toBe(10);
  });

  it('a missing ContentLength counts as size 0, not a crash', async () => {
    send.mockResolvedValueOnce({});
    const [f] = await service.getFileSizes([file('doc/empty.pdf')]);
    expect(f).toMatchObject({ size: 0, isExists: true });
  });
});
