/**
 * Signed document links (plan signed-doc-links-plan-2026-12-16, Phase 2).
 *
 * A short-lived SigV4 query-signed GET for ONE case document key on the Spaces **origin** host (never the CDN host:
 * DigitalOcean's CDN does not cache presigned URLs and may bill their bytes twice). Minted only by the server, after the
 * per-document gate, and handed to the browser as `cUrl` next to `cPath`, so the viewer can stop depending on public
 * reads of the bucket. Signing is local (no request reaches storage).
 *
 * - Only keys the download app's GET /download would serve are signed (`doc/case<uuid | integer>/<file>`); profile
 *   photos, backups, exports and anything else get no link.
 * - The signing time is rounded down to the start of a window (default 1 hour) and the link lives two windows, so one
 *   user re-opening a document inside a window gets the same URL and the browser can revalidate it instead of
 *   downloading again; `response-cache-control: private, no-cache` makes the browser revalidate every time, so a file
 *   rewritten in place (pagination, OCR) is never shown stale and no shared cache keeps it.
 * - A signing failure answers `null` (no link): the read still succeeds and the front end falls back to the old path.
 *
 * Switched on by `DOC_SIGNED_URLS=on` (see documentLinkSignerFromEnv); the documents feature issues links only when its
 * per-document access gate is on as well.
 */
import { GetObjectCommand, S3Client } from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';
import { Logger } from '@nestjs/common';

/**
 * The only object layout a document link is made for: `doc/case<id>/<file>`, <id> a case uuid or a legacy integer case
 * id, exactly three segments, a file name without slash, backslash or control character and not `.` / `..`. The same
 * rule as the download app's GET /download (apps/download/src/auth/download-access.ts, DOCUMENT_KEY_RE); a spec keeps
 * the two in step.
 */
const DOCUMENT_KEY_RE = /^doc\/case([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[1-9][0-9]{0,8})\/([^/\\\u0000-\u001f\u007f]{1,512})$/;

/** True when `key` is a case document key a link may be signed for. */
export function isDocumentStorageKey(key: unknown): key is string {
  if (typeof key !== 'string') return false;
  const m = DOCUMENT_KEY_RE.exec(key);
  return !!m && m[2] !== '.' && m[2] !== '..';
}

/** The start of the `windowSeconds` window `now` falls in (UTC epoch based). */
export function signingWindowStart(now: Date, windowSeconds: number): Date {
  const windowMs = windowSeconds * 1000;
  return new Date(Math.floor(now.getTime() / windowMs) * windowMs);
}

/** What the signer needs. The secret is kept by the S3 client only, never in `settings`. */
export interface DocumentLinkSignerConfig {
  readonly endpoint: string;
  readonly region: string;
  readonly bucket: string;
  readonly accessKeyId: string;
  readonly secretAccessKey: string;
  /** Length of one signing window; a link lives two windows. */
  readonly windowSeconds: number;
  /** Path-style addressing (MinIO stacks); Spaces uses the bucket subdomain. */
  readonly pathStyle: boolean;
}

/** The signer's non-secret settings, for logs and tests. */
export interface DocumentLinkSignerSettings {
  readonly endpoint: string;
  readonly region: string;
  readonly bucket: string;
  readonly windowSeconds: number;
  readonly pathStyle: boolean;
}

/** Test seams: the presign function and the clock. */
export interface DocumentLinkSignerDeps {
  readonly presign?: typeof getSignedUrl;
  readonly now?: () => Date;
}

/** Same response header overrides on every link (they are part of the signature). */
const RESPONSE_DISPOSITION = 'inline';
const RESPONSE_CACHE_CONTROL = 'private, no-cache';

const DEFAULT_WINDOW_SECONDS = 3600;
const MIN_WINDOW_SECONDS = 300;
const MAX_WINDOW_SECONDS = 43200;

/** Signs document links on DigitalOcean Spaces (or MinIO) with the app's storage key. */
export class SpacesDocumentLinkSigner {
  private readonly logger = new Logger('DocumentLinkSigner');
  private readonly client: S3Client;
  private readonly presign: typeof getSignedUrl;
  private readonly now: () => Date;
  readonly settings: DocumentLinkSignerSettings;

  constructor(config: DocumentLinkSignerConfig, deps: DocumentLinkSignerDeps = {}) {
    this.client = new S3Client({
      endpoint: config.endpoint,
      region: config.region,
      forcePathStyle: config.pathStyle,
      credentials: { accessKeyId: config.accessKeyId, secretAccessKey: config.secretAccessKey },
    });
    this.presign = deps.presign ?? getSignedUrl;
    this.now = deps.now ?? (() => new Date());
    this.settings = Object.freeze({
      endpoint: config.endpoint,
      region: config.region,
      bucket: config.bucket,
      windowSeconds: config.windowSeconds,
      pathStyle: config.pathStyle,
    });
  }

  /** A link for `key`, or null when `key` is not a case document or signing failed. Never logs the link. */
  async sign(key: string): Promise<string | null> {
    if (!isDocumentStorageKey(key)) return null;
    const { bucket, windowSeconds } = this.settings;
    try {
      return await this.presign(
        this.client,
        new GetObjectCommand({ Bucket: bucket, Key: key, ResponseContentDisposition: RESPONSE_DISPOSITION, ResponseCacheControl: RESPONSE_CACHE_CONTROL }),
        { expiresIn: windowSeconds * 2, signingDate: signingWindowStart(this.now(), windowSeconds) },
      );
    } catch (error) {
      this.logger.warn(`document link not signed: ${(error as Error)?.message ?? error}`);
      return null;
    }
  }
}

/**
 * Environment the signer reads (`process.env` fits): DOC_SIGNED_URLS, DOC_SIGNED_URL_WINDOW_SECONDS, and the names the
 * download app already uses for the same bucket: DO_SPACES_ENDPOINT, DO_SPACES_REGION, DO_SPACES_BUCKET_NAME,
 * DO_SPACES_KEY, DO_SPACES_SECRET, DO_S3.
 */
export type DocumentLinkSignerEnv = Readonly<Record<string, string | undefined>>;

/**
 * The signer when `DOC_SIGNED_URLS` is exactly `on` and every storage setting is present; otherwise null (links off).
 * Missing settings with the switch on are logged by name only, never by value.
 */
export function documentLinkSignerFromEnv(env: DocumentLinkSignerEnv = process.env): SpacesDocumentLinkSigner | null {
  if (env.DOC_SIGNED_URLS !== 'on') return null;
  const required = {
    DO_SPACES_ENDPOINT: env.DO_SPACES_ENDPOINT,
    DO_SPACES_BUCKET_NAME: env.DO_SPACES_BUCKET_NAME,
    DO_SPACES_KEY: env.DO_SPACES_KEY,
    DO_SPACES_SECRET: env.DO_SPACES_SECRET,
  };
  const missing = Object.entries(required).filter(([, value]) => !value || !value.trim()).map(([name]) => name);
  if (missing.length) {
    new Logger('DocumentLinkSigner').error(`DOC_SIGNED_URLS=on but ${missing.join(', ')} not set: document links stay off`);
    return null;
  }
  return new SpacesDocumentLinkSigner({
    endpoint: env.DO_SPACES_ENDPOINT.trim(),
    region: env.DO_SPACES_REGION?.trim() || 'sgp1',
    bucket: env.DO_SPACES_BUCKET_NAME.trim(),
    accessKeyId: env.DO_SPACES_KEY.trim(),
    secretAccessKey: env.DO_SPACES_SECRET.trim(),
    windowSeconds: windowFrom(env.DOC_SIGNED_URL_WINDOW_SECONDS),
    pathStyle: env.DO_S3 === 'MINIO',
  });
}

function windowFrom(raw: string | undefined): number {
  const n = Number(raw);
  if (!raw || !Number.isFinite(n)) return DEFAULT_WINDOW_SECONDS;
  return Math.min(MAX_WINDOW_SECONDS, Math.max(MIN_WINDOW_SECONDS, Math.floor(n)));
}
