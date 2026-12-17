/**
 * Retry rules for storage (DigitalOcean Spaces / S3) calls made by the download worker.
 *
 * Spaces answers 503 ("slow down") when it is flooded with requests. A HEAD has no
 * response body, so the AWS SDK names that error `UnknownError`; only
 * `$metadata.httpStatusCode` tells it was a 503. The rules therefore key on the status.
 */

/** Total attempts (first try + retries) for one request on the worker's shared storage client. */
export const STORAGE_MAX_ATTEMPTS = 6;

/** Size check: attempts for one file whose size keeps failing while other files succeed. */
export const SIZE_MAX_ATTEMPTS_PER_FILE = 20;

/** Size check: give up when Spaces has refused every new request for this long. */
export const SIZE_THROTTLE_BUDGET_MS = 60_000;

/**
 * Size check: requests started per second when S3_SIZE_MAX_PER_SECOND is not set or invalid.
 * Spaces allows 800 operations per second per bucket, shared with every other app.
 */
export const SIZE_MAX_PER_SECOND_DEFAULT = 300;
const SIZE_MAX_PER_SECOND_MAX = 800;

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
 * Wait before the next try, "equal jitter": between half and all of
 * 500 ms x 2^(failedAttempts - 1), never more than 10 s. The floor keeps every wait real.
 */
export function backoffDelayMs(failedAttempts: number, random: () => number = Math.random): number {
  const ceiling = Math.min(BACKOFF_CAP_MS, BACKOFF_BASE_MS * 2 ** (failedAttempts - 1));
  return Math.floor(ceiling / 2 + (random() * ceiling) / 2);
}

/** A whole number from 1 up, from a setting; null when the setting is missing or not one. */
function wholeNumberSetting(raw: unknown): number | null {
  const text = typeof raw === 'number' ? String(raw) : typeof raw === 'string' ? raw.trim() : '';
  if (!/^\d+$/.test(text)) return null;
  const value = Number(text);
  return value < 1 ? null : value;
}

/** Parse the S3_SIZE_CONCURRENCY setting: a whole number from 1, at most 50; anything else gives the fallback. */
export function resolveSizeConcurrency(raw: unknown, fallback: number = SIZE_CONCURRENCY_DEFAULT): number {
  const value = wholeNumberSetting(raw);
  return value === null ? fallback : Math.min(value, SIZE_CONCURRENCY_MAX);
}

/** Parse the S3_SIZE_MAX_PER_SECOND setting: a whole number from 1, at most 800; anything else gives the fallback. */
export function resolveSizeRate(raw: unknown, fallback: number = SIZE_MAX_PER_SECOND_DEFAULT): number {
  const value = wholeNumberSetting(raw);
  return value === null ? fallback : Math.min(value, SIZE_MAX_PER_SECOND_MAX);
}
