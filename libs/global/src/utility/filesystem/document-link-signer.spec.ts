import { S3Client } from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';

import { parseDocumentKey } from 'apps/download/src/auth/download-access';
import {
  documentLinkSignerFromEnv,
  isDocumentStorageKey,
  signingWindowStart,
  SpacesDocumentLinkSigner,
} from './document-link-signer';

/*
 * Signed document links (plan signed-doc-links-plan-2026-12-16, Phase 2): a short-lived SigV4 query-signed GET on the
 * Spaces ORIGIN host for one case document key, minted only by the server after the per-document gate. These specs pin
 * what the signer will and will not sign, the shape of the URL, and that it is the same URL inside one time window (so
 * the browser can revalidate it) and a new one in the next. Signing is local: no request reaches any storage.
 */

const UUID_CASE = '0b6f1c3e-8d2a-4f6b-9c1d-2e3f4a5b6c7d';
const CONFIG = Object.freeze({
  endpoint: 'https://sgp1.digitaloceanspaces.com',
  region: 'sgp1',
  bucket: 'etabella',
  accessKeyId: 'TEST_ACCESS_KEY_NOT_REAL',
  secretAccessKey: 'test-secret-not-real',
  windowSeconds: 3600,
  pathStyle: false,
});

/** Keys and whether a document link may be signed for them (the download app's GET /download key rule). */
const KEY_TABLE: ReadonlyArray<readonly [unknown, boolean]> = [
  [`doc/case${UUID_CASE}/file_0123456789abcdef0123456789abcdef.pdf`, true],
  ['doc/case139/dc_01714564036291.pdf', true],
  ['doc/case1131/file_583043242028.PDF', true],
  ['doc/case22/Witness statement (final) v2.docx', true],
  ['doc/case0/x.pdf', false],
  ['doc/case1/../x.pdf', false],
  ['doc/case1/..', false],
  ['doc/case1/.', false],
  ['doc/case1/sub/x.pdf', false],
  ['/doc/case1/x.pdf', false],
  ['profile/users/a.png', false],
  ['project/etabella.backup', false],
  ['https://etabella.sgp1.cdn.digitaloceanspaces.com/doc/case1/x.pdf', false],
  ['doc/case1/a\\b.pdf', false],
  ['doc/case1/line\nbreak.pdf', false],
  ['', false],
  [null, false],
  [undefined, false],
  [42, false],
];

describe('isDocumentStorageKey', () => {
  it.each(KEY_TABLE)('%p -> %p', (key, ok) => {
    expect(isDocumentStorageKey(key)).toBe(ok);
  });

  it('agrees with the download app key rule on every case (drift guard)', () => {
    for (const [key, ok] of KEY_TABLE) expect([key, parseDocumentKey(key) !== null]).toEqual([key, ok]);
  });
});

describe('signingWindowStart', () => {
  it('rounds down to the start of the window', () => {
    expect(signingWindowStart(new Date('2026-12-16T10:59:59.999Z'), 3600).toISOString()).toBe('2026-12-16T10:00:00.000Z');
    expect(signingWindowStart(new Date('2026-12-16T11:00:00.000Z'), 3600).toISOString()).toBe('2026-12-16T11:00:00.000Z');
    expect(signingWindowStart(new Date('2026-12-16T11:07:30.000Z'), 300).toISOString()).toBe('2026-12-16T11:05:00.000Z');
  });
});

describe('SpacesDocumentLinkSigner', () => {
  function fakePresign() {
    const calls: Array<{ input: Record<string, unknown>; options: Record<string, unknown> }> = [];
    const presign = jest.fn(async (_client: unknown, command: { input: Record<string, unknown> }, options: Record<string, unknown>) => {
      calls.push({ input: command.input, options });
      return 'https://signed.example/x';
    });
    return { presign, calls };
  }

  it('signs nothing for a key that is not a case document, and never calls the presigner', async () => {
    const { presign } = fakePresign();
    const signer = new SpacesDocumentLinkSigner(CONFIG, { presign: presign as never, now: () => new Date('2026-12-16T10:30:00Z') });
    for (const [key, ok] of KEY_TABLE) if (!ok) await expect(signer.sign(key as string)).resolves.toBeNull();
    expect(presign).not.toHaveBeenCalled();
  });

  it('asks for an inline, revalidate-every-time GET of exactly that key, valid two windows from the window start', async () => {
    const { presign, calls } = fakePresign();
    const signer = new SpacesDocumentLinkSigner(CONFIG, { presign: presign as never, now: () => new Date('2026-12-16T10:30:00Z') });
    await expect(signer.sign('doc/case139/dc_01714564036291.pdf')).resolves.toBe('https://signed.example/x');
    expect(calls).toHaveLength(1);
    expect(calls[0].input).toEqual({
      Bucket: 'etabella',
      Key: 'doc/case139/dc_01714564036291.pdf',
      ResponseContentDisposition: 'inline',
      ResponseCacheControl: 'private, no-cache',
    });
    expect(calls[0].options).toEqual({ expiresIn: 7200, signingDate: new Date('2026-12-16T10:00:00Z') });
  });

  it('answers null (no link) when the presigner fails, instead of failing the read', async () => {
    const presign = jest.fn(async () => { throw new Error('clock or config broken'); });
    const signer = new SpacesDocumentLinkSigner(CONFIG, { presign: presign as never });
    await expect(signer.sign('doc/case139/dc_01714564036291.pdf')).resolves.toBeNull();
  });

  describe('with the real presigner (local signing, no request is made)', () => {
    const at = (iso: string) => new SpacesDocumentLinkSigner(CONFIG, { now: () => new Date(iso) });

    it('is a URL on the bucket origin host, never the CDN host, with the key path-encoded and a 2-window expiry', async () => {
      const url = new URL((await at('2026-12-16T10:30:00Z').sign('doc/case22/Witness statement (final) v2.docx')) as string);
      expect(url.protocol).toBe('https:');
      expect(url.host).toBe('etabella.sgp1.digitaloceanspaces.com');
      expect(url.host).not.toContain('.cdn.');
      expect(url.pathname).toBe('/doc/case22/Witness%20statement%20%28final%29%20v2.docx');
      expect(url.searchParams.get('X-Amz-Expires')).toBe('7200');
      expect(url.searchParams.get('X-Amz-Date')).toBe('20261216T100000Z');
      expect(url.searchParams.get('X-Amz-SignedHeaders')).toBe('host');
      expect(url.searchParams.get('response-content-disposition')).toBe('inline');
      expect(url.searchParams.get('response-cache-control')).toBe('private, no-cache');
      expect(url.searchParams.get('X-Amz-Credential')).toMatch(/^TEST_ACCESS_KEY_NOT_REAL\/20261216\/sgp1\/s3\/aws4_request$/);
      expect(url.toString()).not.toContain(CONFIG.secretAccessKey);
    });

    it('gives the same URL inside one window and a different one in the next window', async () => {
      const key = 'doc/case139/dc_01714564036291.pdf';
      const a = await at('2026-12-16T10:01:00Z').sign(key);
      const b = await at('2026-12-16T10:59:00Z').sign(key);
      const c = await at('2026-12-16T11:00:00Z').sign(key);
      expect(a).toBe(b);
      expect(c).not.toBe(a);
    });

    it('uses the path style a MinIO stack needs', async () => {
      const signer = new SpacesDocumentLinkSigner({ ...CONFIG, endpoint: 'http://minio:9000', pathStyle: true }, { now: () => new Date('2026-12-16T10:30:00Z') });
      const url = new URL((await signer.sign('doc/case139/dc_01714564036291.pdf')) as string);
      expect(url.origin).toBe('http://minio:9000');
      expect(url.pathname).toBe('/etabella/doc/case139/dc_01714564036291.pdf');
    });

    it('is the URL getSignedUrl gives for the same input (no hand-made signature)', async () => {
      const client = new S3Client({ endpoint: CONFIG.endpoint, region: CONFIG.region, credentials: { accessKeyId: CONFIG.accessKeyId, secretAccessKey: CONFIG.secretAccessKey } });
      const { GetObjectCommand } = await import('@aws-sdk/client-s3');
      const expected = await getSignedUrl(client, new GetObjectCommand({ Bucket: 'etabella', Key: 'doc/case1/x.pdf', ResponseContentDisposition: 'inline', ResponseCacheControl: 'private, no-cache' }), { expiresIn: 7200, signingDate: new Date('2026-12-16T10:00:00Z') });
      await expect(at('2026-12-16T10:45:00Z').sign('doc/case1/x.pdf')).resolves.toBe(expected);
    });
  });
});

describe('documentLinkSignerFromEnv', () => {
  const FULL = Object.freeze({
    DOC_SIGNED_URLS: 'on',
    DO_SPACES_ENDPOINT: 'https://sgp1.digitaloceanspaces.com',
    DO_SPACES_BUCKET_NAME: 'etabella',
    DO_SPACES_KEY: 'TEST_ACCESS_KEY_NOT_REAL',
    DO_SPACES_SECRET: 'test-secret-not-real',
  });

  it('is off (null) unless DOC_SIGNED_URLS is exactly "on"', () => {
    expect(documentLinkSignerFromEnv({ ...FULL, DOC_SIGNED_URLS: undefined })).toBeNull();
    expect(documentLinkSignerFromEnv({ ...FULL, DOC_SIGNED_URLS: 'true' })).toBeNull();
    expect(documentLinkSignerFromEnv({ ...FULL, DOC_SIGNED_URLS: 'ON ' })).toBeNull();
    expect(documentLinkSignerFromEnv(FULL)).toBeInstanceOf(SpacesDocumentLinkSigner);
  });

  it('is null, without throwing, when any storage setting is missing', () => {
    for (const name of ['DO_SPACES_ENDPOINT', 'DO_SPACES_BUCKET_NAME', 'DO_SPACES_KEY', 'DO_SPACES_SECRET']) {
      expect(() => documentLinkSignerFromEnv({ ...FULL, [name]: '' })).not.toThrow();
      expect(documentLinkSignerFromEnv({ ...FULL, [name]: '' })).toBeNull();
    }
  });

  it('reads the window (default 1 hour, kept between 5 minutes and 12 hours), the region (default sgp1) and the MinIO path style', () => {
    expect((documentLinkSignerFromEnv(FULL) as SpacesDocumentLinkSigner).settings).toMatchObject({ windowSeconds: 3600, region: 'sgp1', pathStyle: false, bucket: 'etabella' });
    expect((documentLinkSignerFromEnv({ ...FULL, DOC_SIGNED_URL_WINDOW_SECONDS: '60' }) as SpacesDocumentLinkSigner).settings.windowSeconds).toBe(300);
    expect((documentLinkSignerFromEnv({ ...FULL, DOC_SIGNED_URL_WINDOW_SECONDS: '999999' }) as SpacesDocumentLinkSigner).settings.windowSeconds).toBe(43200);
    expect((documentLinkSignerFromEnv({ ...FULL, DOC_SIGNED_URL_WINDOW_SECONDS: 'abc' }) as SpacesDocumentLinkSigner).settings.windowSeconds).toBe(3600);
    expect((documentLinkSignerFromEnv({ ...FULL, DO_SPACES_REGION: 'ams3' }) as SpacesDocumentLinkSigner).settings.region).toBe('ams3');
    expect((documentLinkSignerFromEnv({ ...FULL, DO_S3: 'MINIO' }) as SpacesDocumentLinkSigner).settings.pathStyle).toBe(true);
  });

  it('never exposes the secret through its settings', () => {
    const settings = (documentLinkSignerFromEnv(FULL) as SpacesDocumentLinkSigner).settings as Record<string, unknown>;
    expect(JSON.stringify(settings)).not.toContain('test-secret-not-real');
    expect(JSON.stringify(settings)).not.toContain('TEST_ACCESS_KEY_NOT_REAL');
  });
});
