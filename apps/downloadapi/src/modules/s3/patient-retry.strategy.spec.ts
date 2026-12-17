import { PatientRetryStrategy } from './patient-retry.strategy';

describe('PatientRetryStrategy', () => {
  it('SERVER_ERROR retries 5 times (6 attempts in all), then stops', async () => {
    const s = new PatientRetryStrategy(6, () => 0);
    let token = await s.acquireInitialRetryToken('sgp1');
    expect(token.getRetryCount()).toBe(0);
    for (let i = 1; i <= 5; i++) {
      token = await s.refreshRetryTokenForRetry(token, { errorType: 'SERVER_ERROR' });
      expect(token.getRetryCount()).toBe(i);
    }
    await expect(s.refreshRetryTokenForRetry(token, { errorType: 'SERVER_ERROR' })).rejects.toThrow();
  });

  it.each(['THROTTLING', 'TRANSIENT'] as const)('%s is retried', async errorType => {
    const s = new PatientRetryStrategy(6, () => 0);
    const token = await s.refreshRetryTokenForRetry(await s.acquireInitialRetryToken('sgp1'), { errorType });
    expect(token.getRetryCount()).toBe(1);
  });

  it('CLIENT_ERROR is never retried', async () => {
    const s = new PatientRetryStrategy(6, () => 0);
    const token = await s.acquireInitialRetryToken('sgp1');
    await expect(s.refreshRetryTokenForRetry(token, { errorType: 'CLIENT_ERROR' })).rejects.toThrow();
  });

  it('waits with the shared back-off (500 ms, then 1 s ceilings)', async () => {
    const s = new PatientRetryStrategy(6, () => 0.999);
    const t1 = await s.refreshRetryTokenForRetry(await s.acquireInitialRetryToken('sgp1'), { errorType: 'SERVER_ERROR' });
    expect(t1.getRetryDelay()).toBe(499);
    const t2 = await s.refreshRetryTokenForRetry(t1, { errorType: 'SERVER_ERROR' });
    expect(t2.getRetryDelay()).toBe(999);
  });

  it('has no shared retry quota: 1,000 parallel requests can each use all their retries', async () => {
    const s = new PatientRetryStrategy(6, () => 0);
    const counts = await Promise.all(
      Array.from({ length: 1000 }, async () => {
        let token = await s.acquireInitialRetryToken('sgp1');
        for (let i = 0; i < 5; i++) token = await s.refreshRetryTokenForRetry(token, { errorType: 'SERVER_ERROR' });
        return token.getRetryCount();
      }),
    );
    expect(counts.every(c => c === 5)).toBe(true);
  });
});
