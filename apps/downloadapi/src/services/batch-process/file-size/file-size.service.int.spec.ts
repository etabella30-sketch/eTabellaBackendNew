/**
 * Integration: FileSizeService with the real AWS SDK S3Client against a local
 * HTTP stub that answers HEAD like DigitalOcean Spaces does (empty bodies).
 * Proves the SDK's real error shape for a body-less 503 is retried.
 */
import * as http from 'http';
import { AddressInfo } from 'net';
import { Test } from '@nestjs/testing';
import { ConfigService } from '@nestjs/config';
import { S3Client } from '@aws-sdk/client-s3';
import { FileSizeService } from './file-size.service';
import { FilePartService } from '../file-part/file-part.service';

const file = (p: string) => ({ nBundledetailid: p, cPath: p, cFilename: p, foldername: 'f', cBatchType: 'S' as const });

describe('FileSizeService against a local S3 stub (real SDK)', () => {
  let server: http.Server;
  let port: number;
  let hits: Record<string, number>;
  let service: FileSizeService;

  beforeAll(async () => {
    server = http.createServer((req, res) => {
      const path = (req.url || '').split('?')[0];
      hits[path] = (hits[path] || 0) + 1;
      if (req.method !== 'HEAD') {
        res.writeHead(405);
        return res.end();
      }
      if (path === '/bkt/busy.pdf') {
        if (hits[path] <= 2) {
          res.writeHead(503);
          return res.end();
        }
        res.writeHead(200, { 'Content-Length': '4321', 'Content-Type': 'application/pdf' });
        return res.end();
      }
      if (path === '/bkt/gone.pdf') {
        res.writeHead(404);
        return res.end();
      }
      if (path === '/bkt/locked.pdf') {
        res.writeHead(403);
        return res.end();
      }
      res.writeHead(500);
      res.end();
    });
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
    port = (server.address() as AddressInfo).port;
  });

  afterAll(async () => {
    await new Promise<void>(resolve => server.close(() => resolve()));
  });

  beforeEach(async () => {
    hits = {};
    const moduleRef = await Test.createTestingModule({
      providers: [
        FileSizeService,
        { provide: ConfigService, useValue: { get: (k: string) => ({ DO_SPACES_BUCKET_NAME: 'bkt' } as Record<string, string>)[k] } },
        { provide: FilePartService, useValue: {} },
      ],
    }).compile();
    service = moduleRef.get(FileSizeService);
    (service as any).s3 = new S3Client({
      endpoint: `http://127.0.0.1:${port}`,
      forcePathStyle: true,
      region: 'us-east-1',
      credentials: { accessKeyId: 'x', secretAccessKey: 'x' },
      maxAttempts: 1,
    });
    jest.spyOn(service as any, 'sleep').mockResolvedValue(undefined);
  });

  it('real SDK: empty-body 503 is retried, then size read', async () => {
    const [f] = await service.getFileSizes([file('busy.pdf')]);
    expect(f).toMatchObject({ size: 4321, isExists: true });
    expect(hits['/bkt/busy.pdf']).toBe(3);
  });

  it('real SDK: 404 -> missing, one request', async () => {
    const [f] = await service.getFileSizes([file('gone.pdf')]);
    expect(f).toMatchObject({ isExists: false });
    expect(hits['/bkt/gone.pdf']).toBe(1);
  });

  it('real SDK: 403 -> fails, one request', async () => {
    await expect(service.getFileSizes([file('locked.pdf')])).rejects.toThrow();
    expect(hits['/bkt/locked.pdf']).toBe(1);
  });
});
