/**
 * Integration: the shared storage client (used for part uploads and reads) with the
 * real AWS SDK against a local HTTP stub that answers 503 four times, then 200.
 */
import * as http from 'http';
import { AddressInfo } from 'net';
import { ConfigService } from '@nestjs/config';
import { GetObjectCommand, S3Client } from '@aws-sdk/client-s3';
import { buildS3ClientConfig } from './s3.module';
import { PatientRetryStrategy } from './patient-retry.strategy';

describe('shared storage client against a local S3 stub (real SDK)', () => {
  let server: http.Server;
  let port: number;
  let hits = 0;

  beforeAll(async () => {
    server = http.createServer((req, res) => {
      hits++;
      if (hits <= 4) {
        res.writeHead(503);
        return res.end();
      }
      res.writeHead(200, { 'Content-Length': '5', 'Content-Type': 'text/plain' });
      res.end('hello');
    });
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
    port = (server.address() as AddressInfo).port;
  });

  afterAll(async () => {
    await new Promise<void>(resolve => server.close(() => resolve()));
  });

  beforeEach(() => {
    hits = 0;
  });

  const cfg = { get: (k: string) => ({ DO_SPACES_ENDPOINT: 'https://sgp1.example', DO_SPACES_KEY: 'x', DO_SPACES_SECRET: 'x' } as Record<string, string>)[k] } as unknown as ConfigService;

  it('production config uses the patient retry strategy', () => {
    const c = buildS3ClientConfig(cfg);
    expect(c.retryStrategy).toBeInstanceOf(PatientRetryStrategy);
    expect(c.region).toBe('sgp1');
    expect(c.endpoint).toBe('https://sgp1.example');
  });

  it('survives four 503s in a row and returns the object', async () => {
    const client = new S3Client({
      ...buildS3ClientConfig(cfg),
      endpoint: `http://127.0.0.1:${port}`,
      forcePathStyle: true,
      retryStrategy: new PatientRetryStrategy(6, () => 0),
    });
    const out = await client.send(new GetObjectCommand({ Bucket: 'bkt', Key: 'k' }));
    expect(await out.Body!.transformToString()).toBe('hello');
    expect(hits).toBe(5);
  });

  it('control: SDK default retry gives up on the same stub', async () => {
    const client = new S3Client({
      region: 'sgp1',
      endpoint: `http://127.0.0.1:${port}`,
      forcePathStyle: true,
      credentials: { accessKeyId: 'x', secretAccessKey: 'x' },
    });
    await expect(client.send(new GetObjectCommand({ Bucket: 'bkt', Key: 'k' }))).rejects.toThrow();
    expect(hits).toBe(3);
  });
});
