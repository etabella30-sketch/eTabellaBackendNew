/**
 * Original load file in the bucket (owner decision D1, 2026-12-18). The same client and settings the upload app uses
 * for the bucket (DO_SPACES_*). The bucket, its policy and every existing object are left as they are:
 *  - putOnce never writes over an object: same size already there = kept as is (a retry); another size = refused;
 *  - no ACL is set on the object (the bucket's own rule applies, unchanged);
 *  - after the write the object is read back (HEAD) and its size checked;
 *  - open streams an object back; a missing one is 404;
 *  - errors never carry the key, the bucket settings or the credentials.
 */
import { DeleteObjectCommand, GetObjectCommand, HeadObjectCommand, PutObjectCommand } from '@aws-sdk/client-s3';
import { Readable } from 'stream';
import { LoadFileOriginalStorage } from './load-file-original.storage';

const KEY = 'cases/22222222-2222-4222-8222-222222222222/uploads/44444444-4444-4444-8444-444444444444/load-file/0f0e0d0c-0b0a-4908-8706-050403020100.xlsx';
const SETTINGS: Record<string, string> = {
  DO_SPACES_ENDPOINT: 'https://sgp1.example-spaces.test', DO_SPACES_KEY: 'AKIA-TEST-KEY', DO_SPACES_SECRET: 'super-secret-value',
  DO_SPACES_BUCKET_NAME: 'etabella-test', DO_S3: 'DO',
};

function notFound(): Error {
  return Object.assign(new Error('NotFound'), { name: 'NotFound', $metadata: { httpStatusCode: 404 } });
}

function setup(o: { settings?: Record<string, string | undefined>; head?: Array<() => any>; put?: () => any; get?: () => any } = {}) {
  const settings = { ...SETTINGS, ...(o.settings ?? {}) };
  const config = { get: (k: string) => settings[k] };
  const heads = [...(o.head ?? [() => { throw notFound(); }, () => ({ ContentLength: 5, ETag: '"etag-1"' })])];
  const send = jest.fn(async (cmd: any) => {
    if (cmd instanceof HeadObjectCommand) {
      const next = heads.shift();
      if (!next) throw new Error('unexpected HEAD');
      return next();
    }
    if (cmd instanceof PutObjectCommand) return (o.put ?? (() => ({ ETag: '"etag-1"' })))();
    if (cmd instanceof GetObjectCommand) return (o.get ?? (() => ({ Body: Readable.from([Buffer.from('hello')]), ContentLength: 5 })))();
    if (cmd instanceof DeleteObjectCommand) throw new Error('DELETE must never be sent');
    throw new Error(`unexpected command ${cmd?.constructor?.name}`);
  });
  const storage = new LoadFileOriginalStorage(config as any);
  storage.client = { send } as any;
  const sent = (type: any) => send.mock.calls.map((c) => c[0]).filter((c) => c instanceof type);
  return { storage, send, sent };
}

describe('LoadFileOriginalStorage.putOnce', () => {
  it('a new key: PUT to the configured bucket with type and size, no ACL, then read back', async () => {
    const { storage, sent } = setup();
    const out = await storage.putOnce(KEY, Buffer.from('hello'), 'text/csv');
    expect(out).toEqual({ already: false, version: '"etag-1"' });
    const [put] = sent(PutObjectCommand);
    expect(put.input).toMatchObject({ Bucket: 'etabella-test', Key: KEY, ContentType: 'text/csv', ContentLength: 5 });
    expect(Buffer.from(put.input.Body).toString()).toBe('hello');
    expect(put.input).not.toHaveProperty('ACL');
    expect(sent(HeadObjectCommand)).toHaveLength(2);
    expect(sent(HeadObjectCommand)[0].input).toEqual({ Bucket: 'etabella-test', Key: KEY });
  });

  it('the same key already there with the same size (a retry): nothing written', async () => {
    const { storage, sent } = setup({ head: [() => ({ ContentLength: 5, VersionId: 'v-7', ETag: '"e"' })] });
    expect(await storage.putOnce(KEY, Buffer.from('hello'), 'text/csv')).toEqual({ already: true, version: 'v-7' });
    expect(sent(PutObjectCommand)).toHaveLength(0);
  });

  it('the same key with another size: refused (409), never written over', async () => {
    const { storage, sent } = setup({ head: [() => ({ ContentLength: 999 })] });
    await expect(storage.putOnce(KEY, Buffer.from('hello'), 'text/csv')).rejects.toMatchObject({ status: 409 });
    expect(sent(PutObjectCommand)).toHaveLength(0);
  });

  it('a failed write: 503, and the error names neither the key nor the settings', async () => {
    const { storage } = setup({ put: () => { throw new Error(`AccessDenied for ${KEY} with super-secret-value`); } });
    const error: any = await storage.putOnce(KEY, Buffer.from('hello'), 'text/csv').catch((e) => e);
    expect(error.status).toBe(503);
    const text = JSON.stringify(error.getResponse()) + error.message;
    for (const secret of [KEY, 'super-secret-value', 'AKIA-TEST-KEY', 'etabella-test', 'example-spaces']) expect(text).not.toContain(secret);
  });

  it('read back with another size: 503 (not called stored)', async () => {
    const { storage } = setup({ head: [() => { throw notFound(); }, () => ({ ContentLength: 3 })] });
    await expect(storage.putOnce(KEY, Buffer.from('hello'), 'text/csv')).rejects.toMatchObject({ status: 503 });
  });

  it('a HEAD that fails for another reason than "not found": 503, nothing written', async () => {
    const { storage, sent } = setup({ head: [() => { throw Object.assign(new Error('timeout'), { $metadata: { httpStatusCode: 500 } }); }] });
    await expect(storage.putOnce(KEY, Buffer.from('hello'), 'text/csv')).rejects.toMatchObject({ status: 503 });
    expect(sent(PutObjectCommand)).toHaveLength(0);
  });

  it('not configured (no bucket): 503, nothing sent', async () => {
    const { storage, send } = setup({ settings: { DO_SPACES_BUCKET_NAME: undefined } });
    await expect(storage.putOnce(KEY, Buffer.from('hello'), 'text/csv')).rejects.toMatchObject({ status: 503 });
    expect(send).not.toHaveBeenCalled();
  });

  it('refuses a key that is not an original load file key (never writes elsewhere in the bucket)', async () => {
    const { storage, send } = setup();
    for (const bad of ['doc/case1/x.pdf', `${KEY}/../../x`, KEY.replace('.xlsx', '.pdf'), `/${KEY}`]) {
      await expect(storage.putOnce(bad, Buffer.from('hello'), 'text/csv')).rejects.toMatchObject({ status: 500 });
    }
    expect(send).not.toHaveBeenCalled();
  });
});

describe('LoadFileOriginalStorage.open', () => {
  it('streams the object with its size', async () => {
    const { storage, sent } = setup();
    const out = await storage.open(KEY);
    expect(out.length).toBe(5);
    const chunks: Buffer[] = [];
    for await (const c of out.stream) chunks.push(Buffer.from(c));
    expect(Buffer.concat(chunks).toString()).toBe('hello');
    expect(sent(GetObjectCommand)[0].input).toEqual({ Bucket: 'etabella-test', Key: KEY });
  });

  it('a missing object: 404', async () => {
    const { storage } = setup({ get: () => { throw Object.assign(new Error('NoSuchKey'), { name: 'NoSuchKey', $metadata: { httpStatusCode: 404 } }); } });
    await expect(storage.open(KEY)).rejects.toMatchObject({ status: 404 });
  });

  it('another failure: 503 without the key', async () => {
    const { storage } = setup({ get: () => { throw new Error(`boom ${KEY}`); } });
    const error: any = await storage.open(KEY).catch((e) => e);
    expect(error.status).toBe(503);
    expect(JSON.stringify(error.getResponse()) + error.message).not.toContain(KEY);
  });
});

describe('LoadFileOriginalStorage client', () => {
  it('is built from the DO_SPACES settings (path style for MinIO), once', () => {
    const minio = new LoadFileOriginalStorage({ get: (k: string) => ({ ...SETTINGS, DO_S3: 'MINIO' } as any)[k] } as any);
    const client: any = minio.client;
    expect(client).toBe(minio.client);
    expect(client.config.forcePathStyle).toBe(true);
    const spaces: any = new LoadFileOriginalStorage({ get: (k: string) => SETTINGS[k] } as any).client;
    expect(spaces.config.forcePathStyle).toBe(false);
  });
});
