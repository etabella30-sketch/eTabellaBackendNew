import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { S3Client, HeadObjectCommand } from '@aws-sdk/client-s3';
import { NodeHttpHandler } from '@aws-sdk/node-http-handler';
import { Agent } from 'https';
import pLimit from 'p-limit';
import { FilePartService } from '../file-part/file-part.service';
import { DefaultService } from '../../default/default.service';
import {
  SIZE_MAX_ATTEMPTS_PER_FILE,
  SIZE_THROTTLE_BUDGET_MS,
  isRetryableS3Error,
  resolveSizeConcurrency,
  resolveSizeRate,
} from './s3-retry';
import { SizeRequestGate } from './size-request-gate';
import { EnrichedFile, filesdetail } from 'apps/downloadapi/src/interfaces/download.interface';

@Injectable()
export class FileSizeService extends DefaultService {

  private readonly logger = new Logger(FileSizeService.name);
  private readonly s3: S3Client;
  /** Size requests in flight at once: S3_SIZE_CONCURRENCY (1-50), default 10. */
  readonly concurrency: number;
  /** Size requests started per second at most: S3_SIZE_MAX_PER_SECOND (1-800), default 300. */
  readonly maxPerSecond: number;

  constructor(private readonly config: ConfigService, private readonly filePartService: FilePartService) {
    super();
    this.concurrency = resolveSizeConcurrency(this.config.get('S3_SIZE_CONCURRENCY'));
    this.maxPerSecond = resolveSizeRate(this.config.get('S3_SIZE_MAX_PER_SECOND'));
    const httpsAgent = new Agent(this.S3_AGGENT);
    this.s3 = new S3Client({
      region: this.config.get('DO_SPACES_REGION'),
      endpoint: this.config.get('DO_SPACES_ENDPOINT'),
      credentials: {
        accessKeyId: this.config.get('DO_SPACES_KEY'),
        secretAccessKey: this.config.get('DO_SPACES_SECRET'),
      },
      //   s3ForcePathStyle: true,
      requestHandler: new NodeHttpHandler({ httpsAgent, ...this.S3_REQUEST_HEANDLER }),
      // headWithRetry and SizeRequestGate own retries (shared pause, no SDK retry quota).
      maxAttempts: 1,
    });
  }

  /** Wait; a method so tests can control time. */
  protected sleep(ms: number): Promise<void> {
    return new Promise(resolve => setTimeout(resolve, ms));
  }

  /**
   * Size of one stored file. A missing file (404) is not an error. Throttling, server
   * errors and network drops make every size request of the job pause together (see
   * SizeRequestGate); the job fails with a clear "Storage busy" error when Spaces keeps
   * refusing for SIZE_THROTTLE_BUDGET_MS, or when this one file has failed
   * SIZE_MAX_ATTEMPTS_PER_FILE times. Any other error ends the job at once.
   */
  async headWithRetry(cPath: string, gate: SizeRequestGate): Promise<{ size: number; isExists: boolean }> {
    for (let attempt = 1; ; attempt++) {
      const startedAt = await gate.acquire();
      try {
        const head = await this.s3.send(
          new HeadObjectCommand({
            Bucket: this.config.get('DO_SPACES_BUCKET_NAME'),
            Key: cPath,
          }),
        );
        gate.succeeded(startedAt);
        return { size: head.ContentLength ?? 0, isExists: true };
      } catch (err: any) {
        if (gate.failure) throw gate.failure; // the job already failed: stop quietly
        const status = err?.$metadata?.httpStatusCode;
        if (err?.name === 'NotFound' || status === 404) {
          gate.succeeded(startedAt);
          this.logger.warn(`File not found: ${cPath}`);
          return { size: 0, isExists: false };
        }
        if (!isRetryableS3Error(err)) {
          gate.fail(err);
          throw err;
        }
        const reason = `HTTP ${status ?? err?.name}`;
        if (attempt >= SIZE_MAX_ATTEMPTS_PER_FILE) {
          const busy = new Error(`Storage busy: could not read size of "${cPath}" after ${SIZE_MAX_ATTEMPTS_PER_FILE} attempts (${reason})`);
          gate.fail(busy);
          throw busy;
        }
        gate.throttled(startedAt, reason, cPath); // throws the job's error once the budget is spent
      }
    }
  }

  /**
   * Fetch sizes and exists flags for a list of files: S3_SIZE_CONCURRENCY at a time,
   * at most S3_SIZE_MAX_PER_SECOND started per second.
   */
  async getFileSizes(files: filesdetail[]): Promise<EnrichedFile[]> {
    this.logger.log(`Fetching sizes for ${files.length} files (${this.concurrency} at a time, at most ${this.maxPerSecond}/s)`);
    const limit = pLimit(this.concurrency);
    const gate = new SizeRequestGate({
      maxPerSecond: this.maxPerSecond,
      budgetMs: SIZE_THROTTLE_BUDGET_MS,
      now: () => Date.now(),
      sleep: ms => this.sleep(ms),
      onPause: p =>
        this.logger.warn(
          `Storage busy (${p.reason}): pausing size checks ${(p.pauseMs / 1000).toFixed(1)} s, wave ${p.wave}, busy ${Math.round(p.busyMs / 1000)} s of ${SIZE_THROTTLE_BUDGET_MS / 1000} s`,
        ),
    });

    const enriched = await Promise.all(
      files.map(file =>
        limit(async () => {
          const { size, isExists } = await this.headWithRetry(file.cPath, gate);
          return { ...file, size, isExists } as EnrichedFile;
        }),
      ),
    );

    this.logger.log(`Fetched sizes for ${enriched.length} files`);
    return enriched;
  }

}
