import { EventEmitter } from 'events';
import { mkdtempSync, rmSync, writeFileSync } from 'fs';
import { tmpdir } from 'os';
import { join } from 'path';

jest.mock('child_process', () => ({ spawn: jest.fn(), exec: jest.fn() }));

import { isolatedSmokeMocker } from '@app/global/testing/isolated-smoke-mocker';
import { Test, TestingModule } from '@nestjs/testing';
import { PaginateService, PAGINATION_FAIL } from './paginate.service';

const childProcess = require('child_process');

/** A child process stand-in that exits with `code` on the next tick (or emits 'error' when code is 'error'). */
function fakeChild(code: number | 'error') {
  const child: any = new EventEmitter();
  child.stdout = new EventEmitter();
  child.stderr = new EventEmitter();
  setImmediate(() => {
    if (code === 'error') {
      child.emit('error', new Error('spawn python ENOENT'));
      child.emit('close', null);
    } else {
      child.emit('close', code);
    }
  });
  return child;
}

describe('PaginateService failure status (P-3)', () => {
  let service: PaginateService;
  let dir: string;

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({ providers: [PaginateService] })
      .useMocker(isolatedSmokeMocker).compile();
    service = module.get(PaginateService);
    dir = mkdtempSync(join(tmpdir(), 'pag-p3-'));
    childProcess.spawn.mockReset();
  });

  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  describe('editFile', () => {
    const job = () => ({ nID: 'f1', cTab: 'A1', cRefpage: '1-2', jPagination: {} });

    it('is true only when python exits 0 AND wrote a non-empty output', async () => {
      const out = join(dir, 'out.pdf');
      childProcess.spawn.mockImplementation(() => { writeFileSync(out, '%PDF-1.7'); return fakeChild(0); });
      await expect(service.editFile(job(), join(dir, 'in.pdf'), out, 'log')).resolves.toBe(true);
    });

    it('is false when python exits 0 but wrote no output (old scripts swallowed errors)', async () => {
      childProcess.spawn.mockImplementation(() => fakeChild(0));
      await expect(service.editFile(job(), join(dir, 'in.pdf'), join(dir, 'missing.pdf'), 'log')).resolves.toBe(false);
    });

    it('is false when the output is empty', async () => {
      const out = join(dir, 'empty.pdf');
      childProcess.spawn.mockImplementation(() => { writeFileSync(out, ''); return fakeChild(0); });
      await expect(service.editFile(job(), join(dir, 'in.pdf'), out, 'log')).resolves.toBe(false);
    });

    it('is false when python exits non-zero, even if a file is there', async () => {
      const out = join(dir, 'out.pdf');
      childProcess.spawn.mockImplementation(() => { writeFileSync(out, '%PDF-1.7'); return fakeChild(1); });
      await expect(service.editFile(job(), join(dir, 'in.pdf'), out, 'log')).resolves.toBe(false);
    });

    it('is false (and does not hang) when python cannot be started', async () => {
      childProcess.spawn.mockImplementation(() => fakeChild('error'));
      await expect(service.editFile(job(), join(dir, 'in.pdf'), join(dir, 'x.pdf'), 'log')).resolves.toBe(false);
    });

    it('exit 3 = a reference does not fit even wrapped and at the smallest size: false, reason no-fit', async () => {
      const element: any = job();
      childProcess.spawn.mockImplementation(() => fakeChild(3));
      await expect(service.editFile(element, join(dir, 'in.pdf'), join(dir, 'x.pdf'), 'log')).resolves.toBe(false);
      expect(element.cFailReason).toBe(PAGINATION_FAIL.noFit);
    });

    it('any other failure leaves no reason of its own (the task records stamp-failed), even after an earlier no-fit', async () => {
      const element: any = { ...job(), cFailReason: PAGINATION_FAIL.noFit };
      childProcess.spawn.mockImplementation(() => fakeChild(1));
      await expect(service.editFile(element, join(dir, 'in.pdf'), join(dir, 'x.pdf'), 'log')).resolves.toBe(false);
      expect(element.cFailReason).toBeUndefined();
    });

    it('hands the exhibit number to the stamper with the rest of the job', async () => {
      const out = join(dir, 'out.pdf');
      childProcess.spawn.mockImplementation(() => { writeFileSync(out, '%PDF-1.7'); return fakeChild(0); });
      await service.editFile({ ...job(), cExhibit: 'C-12', jPagination: { label: 'both' } }, join(dir, 'in.pdf'), out, 'log');
      const sent = JSON.parse(childProcess.spawn.mock.calls[0][1][1]);
      expect(sent).toEqual(expect.objectContaining({ cExhibit: 'C-12', jPagination: { label: 'both' }, output: out }));
    });
  });

  describe('failBeforeDownload', () => {
    it('a file without a tab reference fails no-tab, as before', () => {
      expect(service.failBeforeDownload({ cTab: '' })).toBe(PAGINATION_FAIL.noTab);
      expect(service.failBeforeDownload({})).toBe(PAGINATION_FAIL.noTab);
    });

    it('a file whose exhibit number could not be read fails exhibit-failed, not stamped with the tab instead', () => {
      expect(service.failBeforeDownload({ cTab: 'A1', bExhibitFailed: true })).toBe(PAGINATION_FAIL.exhibit);
    });

    it('any other file goes on to the download', () => {
      expect(service.failBeforeDownload({ cTab: 'A1' })).toBeNull();
      expect(service.failBeforeDownload({ cTab: 'A1', cExhibit: '' })).toBeNull();
    });
  });

  describe('uploadAndRecord', () => {
    const job = () => ({
      element: { nID: 'f1', cPath: 'doc/case1/a.pdf', cRefpage: '1-2' },
      sessionFolder: dir, originalFileName: 'a.pdf',
    });

    it('upload failure records F with reason upload-failed and keeps the S3 versions', async () => {
      jest.spyOn(service, 'uploadStamped').mockRejectedValue(new Error('AccessDenied'));
      const progress = jest.spyOn(service, 'update_progress').mockResolvedValue(undefined);
      const versions = jest.spyOn(service, 'removeOldVersion').mockResolvedValue('v2');

      await expect(service.uploadAndRecord(job(), 't1', 'u1', 'l1', 'log')).resolves.toBe(false);

      expect(progress).toHaveBeenCalledWith('t1', 'u1', 'l1', job().element, 'F', undefined, PAGINATION_FAIL.upload);
      expect(progress).not.toHaveBeenCalledWith(expect.anything(), expect.anything(), expect.anything(), expect.anything(), 'C', expect.anything());
      expect(versions).not.toHaveBeenCalled();
    });

    it('upload success records C with the latest version', async () => {
      jest.spyOn(service, 'uploadStamped').mockResolvedValue(undefined);
      const progress = jest.spyOn(service, 'update_progress').mockResolvedValue(undefined);
      jest.spyOn(service, 'removeOldVersion').mockResolvedValue('v2');

      await expect(service.uploadAndRecord(job(), 't1', 'u1', 'l1', 'log')).resolves.toBe(true);

      expect(progress).toHaveBeenCalledWith('t1', 'u1', 'l1', job().element, 'C', 'v2');
    });
  });

  describe('update_progress', () => {
    it('passes the failure reason to the SP', async () => {
      const db = (service as any).db;
      db.executeRef = jest.fn().mockResolvedValue({ success: true, data: [] });
      jest.spyOn(service, 'insertLog').mockResolvedValue(undefined);

      await service.update_progress('t1', 'u1', 'l1', { nID: 'f1', cRefpage: '1-2' }, 'F', undefined, PAGINATION_FAIL.stamp);

      expect(db.executeRef).toHaveBeenCalledWith('pagination_update_progress',
        expect.objectContaining({ nID: 'f1', cStatus: 'F', cReason: PAGINATION_FAIL.stamp }));
    });

    it('reasons are plain codes the SP can put into its JSON text safely', () => {
      for (const reason of Object.values(PAGINATION_FAIL)) {
        expect(reason).toMatch(/^[a-z-]+$/);
      }
    });
  });
});
