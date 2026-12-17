import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { S3Client, HeadObjectCommand } from '@aws-sdk/client-s3';
import { NodeHttpHandler } from '@aws-sdk/node-http-handler';
import { Agent } from 'https';
import pLimit from 'p-limit';
import { FilePartService } from '../file-part/file-part.service';
import { DefaultService } from '../../default/default.service';
import { SIZE_HEAD_MAX_ATTEMPTS, backoffDelayMs, isRetryableS3Error, resolveSizeConcurrency } from './s3-retry';
import { EnrichedFile, filesdetail } from 'apps/downloadapi/src/interfaces/download.interface';

@Injectable()
export class FileSizeService extends DefaultService {

  private readonly logger = new Logger(FileSizeService.name);
  private readonly s3: S3Client;
  /** Size requests in flight at once: S3_SIZE_CONCURRENCY (1-50), default 10. */
  readonly concurrency: number;

  constructor(private readonly config: ConfigService, private readonly filePartService: FilePartService) {
    super();
    this.concurrency = resolveSizeConcurrency(this.config.get('S3_SIZE_CONCURRENCY'));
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
      // headWithRetry owns retries (patient back-off, no shared retry quota).
      maxAttempts: 1,
    });
  }

  /** Wait between tries; a method so tests can skip the wait. */
  protected sleep(ms: number): Promise<void> {
    return new Promise(resolve => setTimeout(resolve, ms));
  }

  /**
   * Size of one stored file. A missing file (404) is not an error. Throttling,
   * server errors and network drops are retried with back-off; after
   * SIZE_HEAD_MAX_ATTEMPTS tries the job fails with a clear "Storage busy" error.
   */
  async headWithRetry(cPath: string): Promise<{ size: number; isExists: boolean }> {
    for (let attempt = 1; ; attempt++) {
      try {
        const head = await this.s3.send(
          new HeadObjectCommand({
            Bucket: this.config.get('DO_SPACES_BUCKET_NAME'),
            Key: cPath,
          }),
        );
        return { size: head.ContentLength ?? 0, isExists: true };
      } catch (err: any) {
        const status = err?.$metadata?.httpStatusCode;
        if (err?.name === 'NotFound' || status === 404) {
          this.logger.warn(`File not found: ${cPath}`);
          return { size: 0, isExists: false };
        }
        if (!isRetryableS3Error(err)) throw err;
        if (attempt >= SIZE_HEAD_MAX_ATTEMPTS) {
          throw new Error(
            `Storage busy: could not read size of "${cPath}" after ${SIZE_HEAD_MAX_ATTEMPTS} attempts (HTTP ${status ?? err?.name})`,
          );
        }
        this.logger.warn(`Size check retry ${attempt}/${SIZE_HEAD_MAX_ATTEMPTS} for ${cPath} (HTTP ${status ?? err?.name})`);
        await this.sleep(backoffDelayMs(attempt));
      }
    }
  }

  /**
   * Fetch sizes and exists flags for a list of files
   */
  async getFileSizes(files: filesdetail[]): Promise<EnrichedFile[]> {
    this.logger.log(`Fetching sizes for ${files.length} files`);
    const limit = pLimit(this.concurrency);
    // Once one file has finally failed the job is lost: start no more requests.
    let aborted = false;

    const enriched = await Promise.all(
      files.map(file =>
        limit(async () => {
          if (aborted) return { ...file, size: 0, isExists: false } as EnrichedFile;
          try {
            const { size, isExists } = await this.headWithRetry(file.cPath);
            return { ...file, size, isExists } as EnrichedFile;
          } catch (err) {
            aborted = true;
            throw err;
          }
        }),
      ),
    );

    this.logger.log(`Fetched sizes for ${enriched.length} files`);
    return enriched;
  }

}
