/**
 * P-7 integration check against the ISOLATED stack's MinIO only (docker/isolated, host port 5909), in its own
 * throwaway bucket `pag-p7-test` (never the `etabella` bucket). Not part of the normal run (the name does not end in
 * .spec.ts). Run:
 *   PAG_MINIO=1 npx jest "--testRegex=paginate\.service\.minio\.int\.ts$"
 * Credentials are read from docker/isolated/env.docker.local (DO_SPACES_KEY / DO_SPACES_SECRET) and never printed.
 */
import { readFileSync, mkdtempSync, writeFileSync, rmSync } from 'fs';
import { tmpdir } from 'os';
import { join } from 'path';
import {
  CreateBucketCommand, DeleteObjectCommand, GetObjectCommand, HeadBucketCommand, ListObjectVersionsCommand,
  PutBucketVersioningCommand, PutObjectCommand, S3Client,
} from '@aws-sdk/client-s3';
import { PaginateService } from './paginate.service';

const RUN = process.env.PAG_MINIO === '1';
const BUCKET = 'pag-p7-test';
const ENDPOINT = 'http://127.0.0.1:5909';

function isolatedCreds() {
  const env = readFileSync(join(__dirname, '../../../../../docker/isolated/env.docker.local'), 'utf8');
  const get = (k: string) => (env.match(new RegExp(`^${k}=(.*)$`, 'm')) || [])[1]?.trim();
  return { accessKeyId: get('DO_SPACES_KEY'), secretAccessKey: get('DO_SPACES_SECRET') };
}

(RUN ? describe : describe.skip)('PaginateService on isolated MinIO (P-7)', () => {
  const s3 = new S3Client({ region: 'us-east-1', endpoint: ENDPOINT, forcePathStyle: true, credentials: isolatedCreds() as any });
  const key = `doc/case-p7/My file; echo pwned 'x' & y.pdf`;
  const twin = `${key}.bak`;
  let service: PaginateService;
  let dir: string;

  beforeAll(async () => {
    await s3.send(new HeadBucketCommand({ Bucket: BUCKET })).catch(() => s3.send(new CreateBucketCommand({ Bucket: BUCKET })));
    await s3.send(new PutBucketVersioningCommand({ Bucket: BUCKET, VersioningConfiguration: { Status: 'Enabled' } }));
    const config: any = { get: (k: string) => ({ DO_SPACES_BUCKET_NAME: BUCKET, DO_SPACES_ENDPOINT: ENDPOINT, DO_S3: 'MINIO' } as any)[k] };
    const log: any = { info: () => undefined, log: () => undefined, error: () => undefined, warn: () => undefined };
    service = new PaginateService({} as any, {} as any, config, log, {} as any);
    (service as any).s3Client = s3;
    dir = mkdtempSync(join(tmpdir(), 'pag-p7-int-'));
  });

  afterAll(async () => {
    // Remove only what this test put in its own bucket.
    const all = await s3.send(new ListObjectVersionsCommand({ Bucket: BUCKET, Prefix: 'doc/case-p7/' }));
    for (const v of [...(all.Versions ?? []), ...(all.DeleteMarkers ?? [])]) {
      await s3.send(new DeleteObjectCommand({ Bucket: BUCKET, Key: v.Key, VersionId: v.VersionId }));
    }
    rmSync(dir, { recursive: true, force: true });
  });

  it('uploads to a key with spaces and shell characters, lists exact-key versions, keeps original + latest', async () => {
    await s3.send(new PutObjectCommand({ Bucket: BUCKET, Key: key, Body: '%PDF original', ContentType: 'application/pdf' }));
    await s3.send(new PutObjectCommand({ Bucket: BUCKET, Key: twin, Body: 'other file' }));
    await s3.send(new PutObjectCommand({ Bucket: BUCKET, Key: key, Body: '%PDF stamped once' }));
    const original = await service.getFirstVersion(key);

    const local = join(dir, 'out.pdf');
    writeFileSync(local, '%PDF stamped twice');
    await service.uploadStamped(local, key);

    const latest = await s3.send(new GetObjectCommand({ Bucket: BUCKET, Key: key }));
    expect(await latest.Body!.transformToString()).toBe('%PDF stamped twice');
    expect(latest.ContentType).toBe('application/pdf');

    const before = await service.getAllVersion(key);
    expect(before!.length).toBe(3);
    expect(before!.every((v) => v.Key === key)).toBe(true);

    const latestId = await service.removeOldVersion(key);
    await new Promise((r) => setTimeout(r, 1500));
    const after = await service.getAllVersion(key);
    expect(after!.map((v) => v.VersionId).sort()).toEqual([latestId, original].sort());

    const orig = await s3.send(new GetObjectCommand({ Bucket: BUCKET, Key: key, VersionId: original! }));
    expect(await orig.Body!.transformToString()).toBe('%PDF original');
    expect((await service.getAllVersion(twin))!.length).toBe(1);
  }, 60000);
});
