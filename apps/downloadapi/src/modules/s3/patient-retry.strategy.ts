import type { RetryErrorInfo, RetryStrategyV2, RetryToken } from '@smithy/types';
import { SIZE_HEAD_MAX_ATTEMPTS, backoffDelayMs } from '../../services/batch-process/file-size/s3-retry';

class PatientRetryToken implements RetryToken {
  constructor(private readonly retryCount: number, private readonly retryDelay: number) {}
  getRetryCount(): number {
    return this.retryCount;
  }
  getRetryDelay(): number {
    return this.retryDelay;
  }
}

/**
 * Retry strategy for the worker's storage client (DigitalOcean Spaces).
 *
 * The SDK default allows 3 attempts with a short wait and draws every retry from a
 * retry quota shared by the whole client. When Spaces answers 503 to a burst of
 * parallel requests, that quota empties and every later error fails at once.
 * This strategy has no shared quota: each request may retry throttling, transient
 * and server errors up to `maxAttempts` attempts in all, with full-jitter back-off
 * (500 ms doubling, at most 10 s). Client errors (4xx) are never retried.
 * Streaming request bodies are never retried by the SDK itself, whatever the strategy.
 */
export class PatientRetryStrategy implements RetryStrategyV2 {
  constructor(
    private readonly maxAttempts: number = SIZE_HEAD_MAX_ATTEMPTS,
    private readonly random: () => number = Math.random,
  ) {}

  async acquireInitialRetryToken(_retryTokenScope: string): Promise<RetryToken> {
    return new PatientRetryToken(0, 0);
  }

  async refreshRetryTokenForRetry(token: RetryToken, errorInfo: RetryErrorInfo): Promise<RetryToken> {
    const retries = token.getRetryCount();
    if (errorInfo.errorType === 'CLIENT_ERROR') {
      throw new Error('Storage error is not retryable');
    }
    if (retries + 1 >= this.maxAttempts) {
      throw new Error(`Storage request failed after ${this.maxAttempts} attempts`);
    }
    return new PatientRetryToken(retries + 1, backoffDelayMs(retries + 1, this.random));
  }

  recordSuccess(_token: RetryToken): void {
    // No shared quota to refill.
  }
}
