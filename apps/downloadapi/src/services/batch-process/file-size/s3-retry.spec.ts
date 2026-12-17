import { backoffDelayMs, isRetryableS3Error, resolveSizeConcurrency } from './s3-retry';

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

describe('backoffDelayMs (full jitter, base 500 ms, cap 10 s)', () => {
  it('max delay doubles per failed attempt', () => {
    expect(backoffDelayMs(1, () => 0.999)).toBe(499);
    expect(backoffDelayMs(2, () => 0.999)).toBe(999);
    expect(backoffDelayMs(3, () => 0.999)).toBe(1998);
  });
  it('is capped at 10 s', () => expect(backoffDelayMs(10, () => 0.999)).toBe(9990));
  it('can be 0 with jitter', () => expect(backoffDelayMs(3, () => 0)).toBe(0));
});

describe('resolveSizeConcurrency', () => {
  it.each([
    [undefined, 10], ['', 10], ['abc', 10], ['0', 10], ['-3', 10], ['2.5', 10],
    ['500', 50], ['1', 1], ['8', 8], [12, 12],
  ])('%p -> %p', (raw, want) => expect(resolveSizeConcurrency(raw)).toBe(want));
});
