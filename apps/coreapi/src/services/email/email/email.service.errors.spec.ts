import { EmailService } from './email.service';

/*
 * GET /email/getemailparse (coreapi, download, export) answers { msg: -1, ... } with HTTP 200 when the .msg cannot be
 * read. Task 18 brief: no reply may carry a storage path, SQL or a dependency's error text. Before fix round 1 the reply
 * repeated the storage client's message (bucket / key / "NoSuchKey" ...). The detail stays in the server log.
 */

const KEY = 'doc/caseaaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/secret-name.msg';
const config = { get: (k: string) => ({ DO_SPACES_BUCKET_NAME: 'etabella-bucket', ATTACHMENT: 'attachment/', DO_S3: 'MINIO' } as Record<string, string>)[k] };

describe('EmailService.getemailparse: a failed read answers a fixed message, the detail is logged', () => {
  let errorLog: jest.SpyInstance;

  beforeEach(() => {
    errorLog = jest.spyOn(console, 'error').mockImplementation(() => undefined);
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
  });

  afterEach(() => jest.restoreAllMocks());

  it('answers { msg: -1, error: <fixed text> } with no storage text when the object cannot be fetched', async () => {
    const service = new EmailService({} as any, config as any);
    const storageError = Object.assign(new Error(`The specified key does not exist. Bucket etabella-bucket, key ${KEY}`), {
      name: 'NoSuchKey', Code: 'NoSuchKey', BucketName: 'etabella-bucket', Key: KEY,
    });
    const send = jest.fn(async () => { throw storageError; });
    (service as any).s3Client = { send };

    const reply = await service.getemailparse({ cPath: KEY, nId: null as any, nMasterid: null as any });

    expect(send).toHaveBeenCalledTimes(1);
    expect(reply).toEqual({ msg: -1, error: 'Could not read the e-mail file' });
    expect(JSON.stringify(reply)).not.toMatch(/S3|NoSuchKey|does not exist|bucket|secret-name|doc\/case/i);
    // The detail is still written to the server log.
    expect(errorLog.mock.calls.some((args) => args.map(String).join(' ').includes('The specified key does not exist'))).toBe(true);
  });
});
