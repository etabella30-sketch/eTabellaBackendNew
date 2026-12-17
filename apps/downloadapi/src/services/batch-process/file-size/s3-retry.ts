/**
 * Retry rules for storage (DigitalOcean Spaces / S3) calls made by the download worker.
 *
 * Spaces answers 503 ("slow down") when it is flooded with requests. A HEAD has no
 * response body, so the AWS SDK names that error `UnknownError`; only
 * `$metadata.httpStatusCode` tells it was a 503. The rules therefore key on the status.
 */

/** Total attempts (first try + retries) for one storage request. */
export const SIZE_HEAD_MAX_ATTEMPTS = 6;

/** Size requests in flight at once when S3_SIZE_CONCURRENCY is not set or invalid. */
export const SIZE_CONCURRENCY_DEFAULT = 10;

const SIZE_CONCURRENCY_MAX = 50;
const BACKOFF_BASE_MS = 500;
const BACKOFF_CAP_MS = 10_000;

const RETRYABLE_STATUS = new Set([429, 500, 502, 503, 504]);
const RETRYABLE_NAMES = new Set([
  'SlowDown',
  'ServiceUnavailable',
  'InternalError',
  'RequestTimeout',
  'TimeoutError',
  'ThrottlingException',
]);
const RETRYABLE_NETWORK_CODES = new Set(['ECONNRESET', 'ETIMEDOUT', 'EPIPE', 'EAI_AGAIN', 'ECONNREFUSED']);

/** True when a storage error is worth retrying: throttling, server error or a network drop. */
export function isRetryableS3Error(err: unknown): boolean {
  if (!err || typeof err !== 'object') return false;
  const e = err as { name?: unknown; code?: unknown; $metadata?: { httpStatusCode?: unknown } };
  const status = e.$metadata?.httpStatusCode;
  if (typeof status === 'number' && RETRYABLE_STATUS.has(status)) return true;
  if (typeof e.name === 'string' && RETRYABLE_NAMES.has(e.name)) return true;
  if (typeof e.code === 'string' && RETRYABLE_NETWORK_CODES.has(e.code)) return true;
  return false;
}

/**
 * Wait before the next try, "full jitter": a random time between 0 and
 * 500 ms x 2^(failedAttempts - 1), never more than 10 s.
 */
export function backoffDelayMs(failedAttempts: number, random: () => number = Math.random): number {
  const ceiling = Math.min(BACKOFF_CAP_MS, BACKOFF_BASE_MS * 2 ** (failedAttempts - 1));
  return Math.floor(random() * ceiling);
}

/** Parse the S3_SIZE_CONCURRENCY setting: a whole number from 1, at most 50; anything else gives the fallback. */
export function resolveSizeConcurrency(raw: unknown, fallback: number = SIZE_CONCURRENCY_DEFAULT): number {
  const text = typeof raw === 'number' ? String(raw) : typeof raw === 'string' ? raw.trim() : '';
  if (!/^\d+$/.test(text)) return fallback;
  const value = Number(text);
  if (value < 1) return fallback;
  return Math.min(value, SIZE_CONCURRENCY_MAX);
}
