import {
  SIZE_MAX_ATTEMPTS_PER_FILE,
  SIZE_MAX_PER_SECOND_DEFAULT,
  SIZE_THROTTLE_BUDGET_MS,
  STORAGE_MAX_ATTEMPTS,
  backoffDelayMs,
  isRetryableS3Error,
  resolveSizeConcurrency,
  resolveSizeRate,
} from './s3-retry';

const e = (name: string, status?: number, code?: string) =>
  Object.assign(new Error(name), { name, code, $metadata: status ? { httpStatusCode: status } : undefined });

describe('isRetryableS3Error', () => {
  it.each([503, 500, 502, 504, 429])('retries HTTP %i even when named UnknownError', s =>
    expect(isRetryableS3Error(e('UnknownError', s))).toBe(true));
  it.each(['SlowDown', 'ServiceUnavailable', 'InternalError', 'RequestTimeout', 'TimeoutError', 'ThrottlingException'])(
    'retries %s', n => expect(isRetryableS3Error(e(n))).toBe(true));
  it.each(['ECONNRESET', 'ETIMEDOUT', 'EPIPE', 'EAI_AGAIN', 'ECONNREFUSED'])('retries network %s', c =>
    expect(isRetryableS3Error(e('Error', undefined, c))).toBe(true));
  it('does not retry 404 / NotFound', () => expect(isRetryableS3Error(e('NotFound', 404))).toBe(false));
  it('does not retry 403', () => expect(isRetryableS3Error(e('Forbidden', 403))).toBe(false));
  it('does not retry 400', () => expect(isRetryableS3Error(e('UnknownError', 400))).toBe(false));
  it('handles non-errors', () => {
    expect(isRetryableS3Error(undefined)).toBe(false);
    expect(isRetryableS3Error('x')).toBe(false);
  });
});

describe('backoffDelayMs (equal jitter, base 500 ms, cap 10 s)', () => {
  it('max delay doubles per failed attempt', () => {
    expect(backoffDelayMs(1, () => 0.999)).toBe(499);
    expect(backoffDelayMs(2, () => 0.999)).toBe(999);
    expect(backoffDelayMs(3, () => 0.999)).toBe(1999);
  });
  it('is capped at 10 s', () => expect(backoffDelayMs(10, () => 0.999)).toBe(9995));
  it('never waits less than half the ceiling', () => {
    expect(backoffDelayMs(1, () => 0)).toBe(250);
    expect(backoffDelayMs(3, () => 0)).toBe(1000);
    expect(backoffDelayMs(10, () => 0)).toBe(5000);
  });
});

describe('limits', () => {
  it('storage calls try 6 times; one size file at most 20; size checks give up after 60 s of refusals', () => {
    expect(STORAGE_MAX_ATTEMPTS).toBe(6);
    expect(SIZE_MAX_ATTEMPTS_PER_FILE).toBe(20);
    expect(SIZE_THROTTLE_BUDGET_MS).toBe(60_000);
    expect(SIZE_MAX_PER_SECOND_DEFAULT).toBe(300);
  });
});

describe('resolveSizeRate (S3_SIZE_MAX_PER_SECOND, 1-800, default 300)', () => {
  it.each([
    [undefined, 300], ['', 300], ['abc', 300], ['0', 300], ['-1', 300], ['2.5', 300],
    ['5000', 800], ['800', 800], ['200', 200], [' 50 ', 50], [50, 50],
  ])('%p -> %p', (raw, want) => expect(resolveSizeRate(raw)).toBe(want));
});

describe('resolveSizeConcurrency', () => {
  it.each([
    [undefined, 10], ['', 10], ['abc', 10], ['0', 10], ['-3', 10], ['2.5', 10],
    ['500', 50], ['1', 1], ['8', 8], [12, 12],
  ])('%p -> %p', (raw, want) => expect(resolveSizeConcurrency(raw)).toBe(want));
});
