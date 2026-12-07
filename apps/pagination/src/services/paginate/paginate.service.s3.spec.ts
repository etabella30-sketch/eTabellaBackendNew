import { mkdtempSync, rmSync, writeFileSync } from 'fs';
import { tmpdir } from 'os';
import { join } from 'path';

jest.mock('child_process', () => ({ spawn: jest.fn(), exec: jest.fn() }));

import { ListObjectVersionsCommand, PutObjectCommand } from '@aws-sdk/client-s3';
import { isolatedSmokeMocker } from '@app/global/testing/isolated-smoke-mocker';
import { Test, TestingModule } from '@nestjs/testing';
import { PaginateService, PAGINATION_FAIL } from './paginate.service';

const childProcess = require('child_process');

/** P-7 (pagination report 2026-12-07): no shell commands for storage; S3 keys go to the SDK verbatim. */
describe('PaginateService storage through the S3 SDK (P-7)', () => {
  let service: PaginateService;
  let send: jest.Mock;
  let dir: string;
  const BUCKET = 'test-bucket';

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({ providers: [PaginateService] })
      .useMocker(isolatedSmokeMocker).compile();
    service = module.get(PaginateService);
    send = jest.fn();
    (service as any).s3Client = { send };
    (service as any).DO_SPACES_BUCKET_NAME = BUCKET;
    dir = mkdtempSync(join(tmpdir(), 'pag-p7-'));
    childProcess.exec.mockReset();
    childProcess.spawn.mockReset();
  });

  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  const versions = (...v: { Key: string; VersionId: string; IsLatest: boolean; LastModified: string }[]) =>
    v.map((x) => ({ ...x, LastModified: new Date(x.LastModified) }));

  describe('uploadStamped', () => {
    it('puts the stamped file at exactly cPath as a PDF, with no shell', async () => {
      const local = join(dir, 'a.pdf');
      writeFileSync(local, '%PDF-1.7 stamped');
      send.mockResolvedValue({});
      const key = "doc/case1/My file; rm -rf $HOME 'x'.pdf";

      await service.uploadStamped(local, key);

      expect(send).toHaveBeenCalledTimes(1);
      const cmd = send.mock.calls[0][0];
      expect(cmd).toBeInstanceOf(PutObjectCommand);
      expect(cmd.input).toEqual(expect.objectContaining({
        Bucket: BUCKET, Key: key, ContentType: 'application/pdf', ContentLength: 16,
      }));
      expect(childProcess.exec).not.toHaveBeenCalled();
      expect(childProcess.spawn).not.toHaveBeenCalled();
    });

    it('rejects when storage refuses the upload', async () => {
      const local = join(dir, 'a.pdf');
      writeFileSync(local, '%PDF');
      send.mockRejectedValue(new Error('AccessDenied'));
      await expect(service.uploadStamped(local, 'doc/case1/a.pdf')).rejects.toThrow('AccessDenied');
    });

    it('rejects when the stamped file is missing', async () => {
      await expect(service.uploadStamped(join(dir, 'none.pdf'), 'doc/case1/a.pdf')).rejects.toThrow();
      expect(send).not.toHaveBeenCalled();
    });
  });

  describe('uploadAndRecord with the SDK', () => {
    const job = () => ({ element: { nID: 'f1', cPath: 'doc/case1/a b.pdf', cRefpage: '1-2' }, sessionFolder: dir, originalFileName: 'a.pdf' });

    it('records F upload-failed when the SDK upload fails, and lists/deletes no versions', async () => {
      writeFileSync(join(dir, 'a.pdf'), '%PDF');
      send.mockRejectedValue(new Error('503 SlowDown'));
      const progress = jest.spyOn(service, 'update_progress').mockResolvedValue(undefined);

      await expect(service.uploadAndRecord(job(), 't1', 'u1', 'l1', 'log')).resolves.toBe(false);

      expect(progress).toHaveBeenCalledWith('t1', 'u1', 'l1', job().element, 'F', undefined, PAGINATION_FAIL.upload);
      expect(send).toHaveBeenCalledTimes(1); // the PutObject only
      expect(childProcess.exec).not.toHaveBeenCalled();
    });
  });

  describe('getAllVersion', () => {
    it('lists versions of the exact key only (a.pdf must not pick up a.pdf.bak), across pages, with no shell', async () => {
      send
        .mockResolvedValueOnce({
          IsTruncated: true, NextKeyMarker: 'doc/a.pdf', NextVersionIdMarker: 'v2',
          Versions: versions(
            { Key: 'doc/a.pdf', VersionId: 'v3', IsLatest: true, LastModified: '2026-03-01' },
            { Key: 'doc/a.pdf', VersionId: 'v2', IsLatest: false, LastModified: '2026-02-01' },
          ),
        })
        .mockResolvedValueOnce({
          IsTruncated: false,
          Versions: versions(
            { Key: 'doc/a.pdf', VersionId: 'v1', IsLatest: false, LastModified: '2026-01-01' },
            { Key: 'doc/a.pdf.bak', VersionId: 'b1', IsLatest: true, LastModified: '2025-12-01' },
          ),
        });

      const all = await service.getAllVersion('doc/a.pdf');

      expect(all.map((v) => v.VersionId)).toEqual(['v3', 'v2', 'v1']);
      expect(send).toHaveBeenCalledTimes(2);
      expect(send.mock.calls[0][0]).toBeInstanceOf(ListObjectVersionsCommand);
      expect(send.mock.calls[0][0].input).toEqual(expect.objectContaining({ Bucket: BUCKET, Prefix: 'doc/a.pdf' }));
      expect(send.mock.calls[1][0].input).toEqual(expect.objectContaining({ KeyMarker: 'doc/a.pdf', VersionIdMarker: 'v2' }));
      expect(childProcess.exec).not.toHaveBeenCalled();
    });

    it('returns null when the key has no versions', async () => {
      send.mockResolvedValue({ IsTruncated: false, Versions: [] });
      await expect(service.getAllVersion('doc/a.pdf')).resolves.toBeNull();
    });

    it('returns null (does not throw) when listing fails', async () => {
      send.mockRejectedValue(new Error('down'));
      await expect(service.getAllVersion('doc/a.pdf')).resolves.toBeNull();
    });
  });

  describe('getFirstVersion', () => {
    it('is the oldest version of the exact key', async () => {
      send.mockResolvedValue({
        IsTruncated: false,
        Versions: versions(
          { Key: 'doc/a.pdf', VersionId: 'v3', IsLatest: true, LastModified: '2026-03-01' },
          { Key: 'doc/a.pdf.bak', VersionId: 'b0', IsLatest: true, LastModified: '2020-01-01' },
          { Key: 'doc/a.pdf', VersionId: 'v1', IsLatest: false, LastModified: '2026-01-01' },
        ),
      });
      await expect(service.getFirstVersion('doc/a.pdf')).resolves.toBe('v1');
      expect(childProcess.exec).not.toHaveBeenCalled();
    });

    it('is null when there are no versions', async () => {
      send.mockResolvedValue({ IsTruncated: false });
      await expect(service.getFirstVersion('doc/a.pdf')).resolves.toBeNull();
    });
  });

  describe('removeOldVersion', () => {
    it('keeps the latest and the oldest, deletes the ones between, and returns the latest id', async () => {
      send.mockImplementation(async (cmd) => {
        if (cmd instanceof ListObjectVersionsCommand) {
          return {
            IsTruncated: false,
            Versions: versions(
              { Key: 'doc/a.pdf', VersionId: 'v3', IsLatest: true, LastModified: '2026-03-01' },
              { Key: 'doc/a.pdf', VersionId: 'v2', IsLatest: false, LastModified: '2026-02-01' },
              { Key: 'doc/a.pdf', VersionId: 'v1', IsLatest: false, LastModified: '2026-01-01' },
            ),
          };
        }
        return {};
      });

      await expect(service.removeOldVersion('doc/a.pdf')).resolves.toBe('v3');
      await new Promise((r) => setImmediate(r));

      const deleted = send.mock.calls.map((c) => c[0]).filter((c) => !(c instanceof ListObjectVersionsCommand)).map((c) => c.input);
      expect(deleted).toEqual([{ Bucket: BUCKET, Key: 'doc/a.pdf', VersionId: 'v2' }]);
    });
  });
});
