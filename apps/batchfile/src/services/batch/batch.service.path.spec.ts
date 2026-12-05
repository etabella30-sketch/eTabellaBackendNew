import { BadRequestException } from '@nestjs/common';
import * as os from 'os';
import * as path from 'path';
import { BatchService } from './batch.service';

/**
 * The batch routes turn a client-supplied cPath into a file under ASSETS. A cPath that climbs out
 * of ASSETS (or is absolute) must be refused before any file is read, with a generic message.
 */
describe('BatchService path containment', () => {
  const assets = path.join(os.tmpdir(), 'batch-assets') + path.sep;
  let service: BatchService;
  let log: { info: jest.Mock; error: jest.Mock };
  let db: { executeRef: jest.Mock };

  const mockRes = () => {
    const res: any = { headersSent: false };
    res.download = jest.fn();
    res.status = jest.fn(() => res);
    res.send = jest.fn(() => res);
    res.json = jest.fn(() => res);
    return res;
  };

  beforeEach(() => {
    log = { info: jest.fn(), error: jest.fn() };
    db = { executeRef: jest.fn() };
    const config: any = { get: jest.fn(() => assets) };
    service = new BatchService(db as any, { emit: jest.fn() } as any, log as any, {} as any, {} as any, config);
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
  });

  afterEach(() => jest.restoreAllMocks());

  describe('downloadFile (GET /batch/download)', () => {
    it('serves a file under ASSETS', () => {
      const res = mockRes();
      service.downloadFile({ cPath: 'doc/caseA/Batch 1.xlsx' }, res);
      expect(res.download).toHaveBeenCalledTimes(1);
      expect(res.download.mock.calls[0][0]).toBe(path.resolve(assets, 'doc', 'caseA', 'Batch 1.xlsx'));
      expect(res.status).not.toHaveBeenCalled();
    });

    it.each([
      ['../../etc/passwd'],
      ['..\\..\\Windows\\win.ini'],
      ['doc/../../x'],
      ['/etc/passwd'],
      ['C:\\Windows\\win.ini'],
      ['a\0b'],
      [''],
    ])('refuses %p with 400 and reads no file', (cPath) => {
      const res = mockRes();
      service.downloadFile({ cPath }, res);
      expect(res.download).not.toHaveBeenCalled();
      expect(res.status).toHaveBeenCalledWith(400);
      const body = JSON.stringify(res.json.mock.calls[0]?.[0] ?? res.send.mock.calls[0]?.[0]);
      expect(body).not.toContain('passwd');
      expect(body).not.toContain('win.ini');
      expect(body).not.toContain(assets.replace(/\\/g, '\\\\'));
    });

    it('answers a failed download with a generic 500 (no error text, no path)', () => {
      const res = mockRes();
      res.download.mockImplementation((_p: string, _n: string, cb: (e: any) => void) =>
        cb(Object.assign(new Error(`ENOENT: no such file or directory, stat '${assets}doc/x.xlsx'`), { code: 'ENOENT' })));
      service.downloadFile({ cPath: 'doc/x.xlsx' }, res);
      expect(res.status).toHaveBeenCalledWith(500);
      const body = JSON.stringify(res.send.mock.calls[0]?.[0] ?? res.json.mock.calls[0]?.[0]);
      expect(body).not.toContain('ENOENT');
      expect(body).not.toContain('doc/x.xlsx');
      expect(log.error.mock.calls.length + log.info.mock.calls.length).toBeGreaterThan(0);
    });

    it('does not try to send a second response when the stream already started', () => {
      const res = mockRes();
      res.download.mockImplementation((_p: string, _n: string, cb: (e: any) => void) => {
        res.headersSent = true;
        cb(new Error('aborted'));
      });
      service.downloadFile({ cPath: 'doc/x.xlsx' }, res);
      expect(res.status).not.toHaveBeenCalled();
    });
  });

  describe('getUploadedFileCols (GET /batch/uploadedfilecols)', () => {
    it('reads a file under ASSETS', async () => {
      const read = jest.spyOn(service, 'uploadFileCols').mockResolvedValue({ msg: 1, data: ['ID'] });
      await expect(service.getUploadedFileCols({ cPath: 'doc/caseA/b.xlsx' })).resolves.toEqual({ msg: 1, data: ['ID'] });
      expect(read).toHaveBeenCalledWith(path.resolve(assets, 'doc', 'caseA', 'b.xlsx'));
    });

    it.each([['../../etc/passwd'], ['/etc/passwd'], ['a/../../x']])('refuses %p and reads no file', async (cPath) => {
      const read = jest.spyOn(service, 'uploadFileCols').mockResolvedValue({ msg: 1 });
      await expect(service.getUploadedFileCols({ cPath })).rejects.toBeInstanceOf(BadRequestException);
      expect(read).not.toHaveBeenCalled();
    });
  });

  describe('uploadfiledata (POST /batch/uploadbatchfile)', () => {
    it('reads a file under ASSETS', async () => {
      const read = jest.spyOn(service, 'readExceldata').mockResolvedValue({ data: null });
      await service.uploadfiledata({ cPath: 'doc/caseA/b.xlsx', column: '' } as any);
      expect(read).toHaveBeenCalledWith(path.resolve(assets, 'doc', 'caseA', 'b.xlsx'));
    });

    it.each([['../../etc/passwd'], ['/etc/passwd'], ['a/../../x']])('refuses %p, reads no file, writes nothing', async (cPath) => {
      const read = jest.spyOn(service, 'readExceldata').mockResolvedValue({ data: [{ ID: 'x' }] });
      await expect(service.uploadfiledata({ cPath, column: '' } as any)).rejects.toBeInstanceOf(BadRequestException);
      expect(read).not.toHaveBeenCalled();
      expect(db.executeRef).not.toHaveBeenCalled();
    });
  });
});
