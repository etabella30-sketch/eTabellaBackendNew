import {
  ConflictException, Injectable, InternalServerErrorException, Logger, NotFoundException, ServiceUnavailableException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { GetObjectCommand, HeadObjectCommand, PutObjectCommand, S3Client } from '@aws-sdk/client-s3';
import { Readable } from 'stream';
import { LOAD_FILE_ORIGINAL_KEY_RE } from './load-file-original';

const NOT_STORED = 'The original load file could not be stored. Try again.';
const NOT_READ = 'The original load file could not be read. Try again.';

/**
 * Original load files in the bucket (owner decision D1, 2026-12-18): the client and settings the upload app already
 * uses (DO_SPACES_ENDPOINT / _KEY / _SECRET / _BUCKET_NAME, DO_S3=MINIO for path style). Nothing here changes the
 * bucket or its policy, sets an ACL, or deletes or writes over an object: an original is written once, at a key no
 * other object can have (cases/<case>/uploads/<batch>/load-file/<random uuid>.<type>), and only such keys are used.
 * Logs and errors never carry a key, the bucket settings or the credentials.
 */
@Injectable()
export class LoadFileOriginalStorage {
  private readonly logger = new Logger('LoadFileOriginalStorage');
  private made?: S3Client;

  constructor(private readonly config: ConfigService) { }

  /** The bucket client (built once, on first use). Replaceable in tests. */
  get client(): S3Client {
    if (!this.made) {
      this.made = new S3Client({
        region: 'sgp1',
        endpoint: this.config.get('DO_SPACES_ENDPOINT'),
        credentials: { accessKeyId: this.config.get('DO_SPACES_KEY') ?? '', secretAccessKey: this.config.get('DO_SPACES_SECRET') ?? '' },
        forcePathStyle: this.config.get('DO_S3') == 'MINIO',
      });
    }
    return this.made;
  }

  set client(value: S3Client) {
    this.made = value;
  }

  /**
   * Writes `body` at `key` unless an object is there already: the same size = a retry, kept as it is (already);
   * another size = 409 (never written over). After a write the object is read back and its size checked.
   * Answers the object's version id (or ETag) when the bucket gives one.
   */
  async putOnce(key: string, body: Buffer, contentType: string): Promise<{ already: boolean; version: string | null }> {
    const bucket = this.bucket(key, NOT_STORED);
    const before = await this.head(bucket, key);
    if (before) {
      if (before.size !== body.length) throw new ConflictException('Another file is already kept for this original load file.');
      return { already: true, version: before.version };
    }
    let put: any;
    try {
      put = await this.client.send(new PutObjectCommand({
        Bucket: bucket, Key: key, Body: body, ContentType: contentType, ContentLength: body.length,
      }));
    } catch (error) {
      this.logger.error(`original load file write failed: ${nameOf(error)}`);
      throw new ServiceUnavailableException(NOT_STORED);
    }
    const after = await this.head(bucket, key);
    if (!after || after.size !== body.length) {
      this.logger.error('original load file write not confirmed by the bucket (size)');
      throw new ServiceUnavailableException(NOT_STORED);
    }
    return { already: false, version: after.version ?? versionOf(put) };
  }

  /** The object at `key` as a stream with its size; 404 when it is not there. */
  async open(key: string): Promise<{ stream: Readable; length: number | null }> {
    const bucket = this.bucket(key, NOT_READ);
    let got: any;
    try {
      got = await this.client.send(new GetObjectCommand({ Bucket: bucket, Key: key }));
    } catch (error) {
      if (isMissing(error)) throw new NotFoundException('The original load file is not in storage.');
      this.logger.error(`original load file read failed: ${nameOf(error)}`);
      throw new ServiceUnavailableException(NOT_READ);
    }
    const body = got?.Body;
    if (!body) throw new ServiceUnavailableException(NOT_READ);
    const stream: Readable = body instanceof Readable ? body : Readable.from(body as AsyncIterable<Uint8Array>);
    const length = Number(got.ContentLength);
    return { stream, length: Number.isSafeInteger(length) && length >= 0 ? length : null };
  }

  /** The bucket name, after checking the key is an original load file key (500: a bug, never a request's doing). */
  private bucket(key: string, failure: string): string {
    if (typeof key !== 'string' || !LOAD_FILE_ORIGINAL_KEY_RE.test(key)) {
      throw new InternalServerErrorException('Not an original load file.');
    }
    const bucket = this.config.get<string>('DO_SPACES_BUCKET_NAME');
    if (!bucket || !this.config.get('DO_SPACES_ENDPOINT')) {
      this.logger.error('original load file storage is not configured');
      throw new ServiceUnavailableException(failure);
    }
    return bucket;
  }

  /** Size and version of the object at `key`, or null when there is none; 503 when the bucket cannot say. */
  private async head(bucket: string, key: string): Promise<{ size: number; version: string | null } | null> {
    try {
      const res: any = await this.client.send(new HeadObjectCommand({ Bucket: bucket, Key: key }));
      return { size: Number(res?.ContentLength), version: versionOf(res) };
    } catch (error) {
      if (isMissing(error)) return null;
      this.logger.error(`original load file check failed: ${nameOf(error)}`);
      throw new ServiceUnavailableException(NOT_STORED);
    }
  }
}

function isMissing(error: any): boolean {
  return error?.name === 'NotFound' || error?.name === 'NoSuchKey' || error?.$metadata?.httpStatusCode === 404;
}

function versionOf(res: any): string | null {
  const v = res?.VersionId ?? res?.ETag;
  return typeof v === 'string' && v ? v.slice(0, 200) : null;
}

/** The error's kind only (its message may hold the key or the endpoint). */
function nameOf(error: any): string {
  const name = typeof error?.name === 'string' ? error.name : 'Error';
  const status = error?.$metadata?.httpStatusCode;
  return status ? `${name} (${status})` : name;
}
