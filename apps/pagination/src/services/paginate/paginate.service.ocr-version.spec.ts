jest.mock('child_process', () => ({ spawn: jest.fn(), exec: jest.fn() }));

import { DeleteObjectCommand, ListObjectVersionsCommand } from '@aws-sdk/client-s3';
import { isolatedSmokeMocker } from '@app/global/testing/isolated-smoke-mocker';
import { Test, TestingModule } from '@nestjs/testing';
import { PaginateService } from './paginate.service';

/**
 * OCR 2026-12-16, decision D11 (a): a document's OCR copy (BDAttributes.cOcrVer, a storage version of the same key)
 * is what pagination stamps when it exists, and pagination never deletes it. Before this, pagination stamped the
 * oldest version and deleted every version between the oldest and the newest, so the searchable copy was lost.
 */
describe('PaginateService and the OCR copy (D11 a)', () => {
  let service: PaginateService;
  let send: jest.Mock;
  const BUCKET = 'test-bucket';
  const v = (VersionId: string, LastModified: string, IsLatest = false) =>
    ({ Key: 'doc/a.pdf', VersionId, IsLatest, LastModified: new Date(LastModified) });
  // v4 = newest stamped, v3 = OCR copy, v2 = an older stamped copy, v1 = the original upload
  const FOUR = [v('v4', '2026-04-01', true), v('v3', '2026-03-01'), v('v2', '2026-02-01'), v('v1', '2026-01-01')];

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({ providers: [PaginateService] })
      .useMocker(isolatedSmokeMocker).compile();
    service = module.get(PaginateService);
    send = jest.fn(async (cmd) => (cmd instanceof ListObjectVersionsCommand ? { IsTruncated: false, Versions: FOUR } : {}));
    (service as any).s3Client = { send };
    (service as any).DO_SPACES_BUCKET_NAME = BUCKET;
    (service as any).db.executeRef = jest.fn();
  });

  const deleted = () => send.mock.calls.map((c) => c[0]).filter((c) => c instanceof DeleteObjectCommand).map((c) => c.input.VersionId);
  const settle = () => new Promise((r) => setImmediate(r));

  describe('removeOldVersion', () => {
    it('never deletes a version it is told to keep (the OCR copy), nor the oldest', async () => {
      await expect(service.removeOldVersion('doc/a.pdf', ['v3'])).resolves.toBe('v4');
      await settle();
      expect(deleted()).toEqual(['v2']);
    });

    it('ignores empty entries in the keep list', async () => {
      await expect(service.removeOldVersion('doc/a.pdf', [null, undefined, ''] as any)).resolves.toBe('v4');
      await settle();
      expect(deleted().sort()).toEqual(['v2', 'v3']);
    });

    it('deletes nothing when told to keep every version, and still answers the newest id', async () => {
      await expect(service.removeOldVersion('doc/a.pdf', [], true)).resolves.toBe('v4');
      await settle();
      expect(deleted()).toEqual([]);
    });
  });

  describe('applyOcrVersion', () => {
    const el = () => ({ nID: 'f1', cPath: 'doc/a.pdf', cFVer: 'v1' }) as Record<string, any>;

    it('stamps the OCR copy and keeps it when storage has it', async () => {
      (service as any).db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, cFVer: 'v1', cOcrVer: 'v3' }]] });
      const e = el();
      await service.applyOcrVersion(e);
      expect((service as any).db.executeRef).toHaveBeenCalledWith('ocr3_versions', { nBundledetailid: 'f1' });
      expect(e.cBaseVer).toBe('v3');
      expect(e.keepVersions).toEqual(['v3']);
      expect(e.bKeepAllVersions).toBeUndefined();
      expect(service.downloadParams(e)).toEqual({ Bucket: BUCKET, Key: 'doc/a.pdf', VersionId: 'v3' });
    });

    it('changes nothing for a file without an OCR copy', async () => {
      (service as any).db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, cFVer: 'v1', cOcrVer: null }]] });
      const e = el();
      await service.applyOcrVersion(e);
      expect(e.cBaseVer).toBeUndefined();
      expect(e.keepVersions).toBeUndefined();
      expect(e.bKeepAllVersions).toBeUndefined();
      expect(service.downloadParams(e)).toEqual({ Bucket: BUCKET, Key: 'doc/a.pdf', VersionId: 'v1' });
    });

    it('changes nothing for a file with no attributes row', async () => {
      (service as any).db.executeRef.mockResolvedValue({ success: true, data: [[]] });
      const e = el();
      await service.applyOcrVersion(e);
      expect(e.cBaseVer).toBeUndefined();
      expect(e.bKeepAllVersions).toBeUndefined();
    });

    it('keeps the OCR copy but stamps the original when storage no longer has the OCR copy', async () => {
      (service as any).db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, cOcrVer: 'gone' }]] });
      const e = el();
      await service.applyOcrVersion(e);
      expect(e.cBaseVer).toBeUndefined();
      expect(e.keepVersions).toEqual(['gone']);
      expect(service.downloadParams(e).VersionId).toBe('v1');
    });

    it.each([
      ['the database answers an error', () => Promise.resolve({ success: false, error: 'function et_ocr3_versions does not exist' })],
      ['the database call throws', () => Promise.reject(new Error('connection lost'))],
    ])('deletes no old version when %s (it cannot know whether an OCR copy exists)', async (_name, answer) => {
      (service as any).db.executeRef.mockImplementation(answer);
      const e = el();
      await service.applyOcrVersion(e);
      expect(e.bKeepAllVersions).toBe(true);
      expect(e.cBaseVer).toBeUndefined();
    });

    it('deletes no old version while OCR is working on the file', async () => {
      (service as any).db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: 1, cOcrVer: null, bOcrBusy: true }]] });
      const e = el();
      await service.applyOcrVersion(e);
      expect(e.bKeepAllVersions).toBe(true);
      expect(e.cBaseVer).toBeUndefined();
    });

    it('unversioned files still download as version "null"', () => {
      expect(service.downloadParams({ cPath: 'doc/a.pdf' }).VersionId).toBe('null');
    });
  });

  describe('uploadAndRecord (checks again right before old versions are removed)', () => {
    let remove: jest.SpyInstance;
    const job = (element: Record<string, any>) => ({ element: { nID: 'f1', cPath: 'doc/a.pdf', ...element }, sessionFolder: '/tmp', originalFileName: 'a.pdf' });
    const answer = (row: Record<string, any> | null) =>
      (service as any).db.executeRef.mockResolvedValue({ success: true, data: [row ? [{ msg: 1, ...row }] : []] });

    beforeEach(() => {
      jest.spyOn(service, 'uploadStamped').mockResolvedValue(undefined);
      jest.spyOn(service, 'update_progress').mockResolvedValue(undefined);
      remove = jest.spyOn(service, 'removeOldVersion').mockResolvedValue('v5');
    });

    it('passes the keep list found before the download', async () => {
      answer({ cOcrVer: 'v3', bOcrBusy: false });
      await service.uploadAndRecord(job({ keepVersions: ['v3'] }), 't1', 'u1', 'l1', 'log');
      expect((service as any).db.executeRef).toHaveBeenCalledWith('ocr3_versions', { nBundledetailid: 'f1' });
      expect(remove).toHaveBeenCalledWith('doc/a.pdf', ['v3'], false);
    });

    it('also keeps an OCR copy recorded while the file was being stamped', async () => {
      answer({ cOcrVer: 'v4', bOcrBusy: false });
      await service.uploadAndRecord(job({}), 't1', 'u1', 'l1', 'log');
      expect(remove).toHaveBeenCalledWith('doc/a.pdf', ['v4'], false);
    });

    it.each([
      ['it was already told to keep everything', {}, { bKeepAllVersions: true }],
      ['OCR is writing the file now', { cOcrVer: null, bOcrBusy: true }, {}],
    ])('deletes nothing when %s', async (_n, row, element) => {
      answer(row);
      await service.uploadAndRecord(job(element), 't1', 'u1', 'l1', 'log');
      expect(remove).toHaveBeenCalledWith('doc/a.pdf', [], true);
    });

    it('deletes nothing when the check fails', async () => {
      (service as any).db.executeRef.mockRejectedValue(new Error('down'));
      await service.uploadAndRecord(job({}), 't1', 'u1', 'l1', 'log');
      expect(remove).toHaveBeenCalledWith('doc/a.pdf', [], true);
    });
  });
});
