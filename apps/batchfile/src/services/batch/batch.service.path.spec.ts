import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import * as os from 'os';
import * as path from 'path';
import { BatchService } from './batch.service';
import { KEY_CASE_ACCESS_SQL } from '@app/global/utility/filesystem/case-file-access';

/**
 * The batch routes turn a client-supplied cPath into a file under ASSETS. A cPath that climbs out
 * of ASSETS (or is absolute) must be refused before any file is read, with a generic message.
 * Inside ASSETS, the file must belong to a case (doc/case<uuid>/...) the caller (token nMasterid)
 * is a member of, or the caller must be a global admin; otherwise 403 and nothing read or written.
 */
describe('BatchService path containment and case access', () => {
  const assets = path.join(os.tmpdir(), 'batch-assets') + path.sep;
  const CASE = '11111111-2222-4333-8444-555555555555';
  const OTHER = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';
  const USER = '99999999-8888-4777-8666-555555555555';
  const own = (name = 'Batch 1.xlsx') => `doc/case${CASE}/${name}`;
  const other = (name = 'Batch 1.xlsx') => `doc/case${OTHER}/${name}`;

  let service: BatchService;
  let log: { info: jest.Mock; error: jest.Mock };
  let db: { executeRef: jest.Mock; rowQuery: jest.Mock };

  /** Membership as the database would answer it: USER is a member of CASE only. */
  const memberOf = (cases: string[]) =>
    jest.fn(async (sql: string, params: any[]) => {
      expect(sql).toBe(KEY_CASE_ACCESS_SQL);
      return { success: true, data: [{ bAllowed: params[0] === USER && cases.includes(params[1]) }] };
    });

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
    db = { executeRef: jest.fn(), rowQuery: memberOf([CASE]) };
    const config: any = { get: jest.fn(() => assets) };
    service = new BatchService(db as any, { emit: jest.fn() } as any, log as any, {} as any, {} as any, config);
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });

  afterEach(() => jest.restoreAllMocks());

  describe('downloadFile (GET /batch/download)', () => {
    it('serves a file of a case the caller is a member of', async () => {
      const res = mockRes();
      await service.downloadFile({ cPath: own(), nMasterid: USER }, res);
      expect(res.download).toHaveBeenCalledTimes(1);
      expect(res.download.mock.calls[0][0]).toBe(path.resolve(assets, 'doc', `case${CASE}`, 'Batch 1.xlsx'));
      expect(res.status).not.toHaveBeenCalled();
      expect(db.rowQuery).toHaveBeenCalledWith(KEY_CASE_ACCESS_SQL, [USER, CASE, null]);
    });

    it('serves any case file to a global admin (the membership SQL answers true)', async () => {
      db.rowQuery = jest.fn(async () => ({ success: true, data: [{ bAllowed: true }] }));
      const res = mockRes();
      await service.downloadFile({ cPath: other(), nMasterid: USER }, res);
      expect(res.download).toHaveBeenCalledTimes(1);
    });

    it.each([
      ['a file of another case', () => other()],
      ['a climb into another case', () => `doc/case${CASE}/../case${OTHER}/Batch 1.xlsx`],
      ['a file of no case', () => 'doc/Batch 1.xlsx'],
      ['a legacy integer case folder', () => 'doc/case1131/Batch 1.xlsx'],
      ['a top-level file', () => 'x.xlsx'],
    ])('refuses %s with 403 and reads no file', async (_what, cPath) => {
      const res = mockRes();
      await service.downloadFile({ cPath: cPath(), nMasterid: USER }, res);
      expect(res.download).not.toHaveBeenCalled();
      expect(res.status).toHaveBeenCalledWith(403);
      const body = JSON.stringify(res.json.mock.calls[0]?.[0]);
      expect(body).not.toContain(OTHER);
      expect(body).not.toContain('doc/');
    });

    it('refuses a caller who is a member of no case with 403', async () => {
      db.rowQuery = memberOf([]);
      const res = mockRes();
      await service.downloadFile({ cPath: own(), nMasterid: USER }, res);
      expect(res.download).not.toHaveBeenCalled();
      expect(res.status).toHaveBeenCalledWith(403);
    });

    it('refuses with 403 when no caller is known', async () => {
      const res = mockRes();
      await service.downloadFile({ cPath: own() }, res);
      expect(res.download).not.toHaveBeenCalled();
      expect(res.status).toHaveBeenCalledWith(403);
      expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('answers a failed access lookup with a generic 500 and reads no file', async () => {
      db.rowQuery = jest.fn(async () => ({ success: false, error: 'relation does not exist' }));
      const res = mockRes();
      await service.downloadFile({ cPath: own(), nMasterid: USER }, res);
      expect(res.download).not.toHaveBeenCalled();
      expect(res.status).toHaveBeenCalledWith(500);
      expect(JSON.stringify(res.json.mock.calls[0]?.[0])).not.toContain('relation');
    });

    it.each([
      ['../../etc/passwd'],
      ['..\\..\\Windows\\win.ini'],
      ['doc/../../x'],
      ['/etc/passwd'],
      ['C:\\Windows\\win.ini'],
      ['a\0b'],
      [''],
    ])('refuses %p with 400, reads no file and asks nothing', async (cPath) => {
      const res = mockRes();
      await service.downloadFile({ cPath, nMasterid: USER }, res);
      expect(res.download).not.toHaveBeenCalled();
      expect(res.status).toHaveBeenCalledWith(400);
      expect(db.rowQuery).not.toHaveBeenCalled();
      const body = JSON.stringify(res.json.mock.calls[0]?.[0] ?? res.send.mock.calls[0]?.[0]);
      expect(body).not.toContain('passwd');
      expect(body).not.toContain('win.ini');
      expect(body).not.toContain(assets.replace(/\\/g, '\\\\'));
    });

    it('answers a failed download with a generic 500 (no error text, no path)', async () => {
      const res = mockRes();
      res.download.mockImplementation((_p: string, _n: string, cb: (e: any) => void) =>
        cb(Object.assign(new Error(`ENOENT: no such file or directory, stat '${assets}${own('x.xlsx')}'`), { code: 'ENOENT' })));
      await service.downloadFile({ cPath: own('x.xlsx'), nMasterid: USER }, res);
      expect(res.status).toHaveBeenCalledWith(500);
      const body = JSON.stringify(res.send.mock.calls[0]?.[0] ?? res.json.mock.calls[0]?.[0]);
      expect(body).not.toContain('ENOENT');
      expect(body).not.toContain('x.xlsx');
      expect(log.error.mock.calls.length + log.info.mock.calls.length).toBeGreaterThan(0);
    });

    it('does not try to send a second response when the stream already started', async () => {
      const res = mockRes();
      res.download.mockImplementation((_p: string, _n: string, cb: (e: any) => void) => {
        res.headersSent = true;
        cb(new Error('aborted'));
      });
      await service.downloadFile({ cPath: own('x.xlsx'), nMasterid: USER }, res);
      expect(res.status).not.toHaveBeenCalled();
    });
  });

  describe('getUploadedFileCols (GET /batch/uploadedfilecols)', () => {
    it('reads a file of a case the caller is a member of', async () => {
      const read = jest.spyOn(service, 'uploadFileCols').mockResolvedValue({ msg: 1, data: ['ID'] });
      await expect(service.getUploadedFileCols({ cPath: own('b.xlsx'), nMasterid: USER })).resolves.toEqual({ msg: 1, data: ['ID'] });
      expect(read).toHaveBeenCalledWith(path.resolve(assets, 'doc', `case${CASE}`, 'b.xlsx'));
    });

    it.each([[() => other('b.xlsx')], [() => 'doc/b.xlsx']])('refuses another case / no case with 403 and reads no file', async (cPath) => {
      const read = jest.spyOn(service, 'uploadFileCols').mockResolvedValue({ msg: 1 });
      await expect(service.getUploadedFileCols({ cPath: cPath(), nMasterid: USER })).rejects.toBeInstanceOf(ForbiddenException);
      expect(read).not.toHaveBeenCalled();
    });

    it('answers a failed lookup with 500 and reads no file', async () => {
      db.rowQuery = jest.fn(async () => { throw new Error('db down'); });
      const read = jest.spyOn(service, 'uploadFileCols').mockResolvedValue({ msg: 1 });
      await expect(service.getUploadedFileCols({ cPath: own('b.xlsx'), nMasterid: USER })).rejects.toBeInstanceOf(InternalServerErrorException);
      expect(read).not.toHaveBeenCalled();
    });

    it.each([['../../etc/passwd'], ['/etc/passwd'], ['a/../../x']])('refuses %p with 400 and reads no file', async (cPath) => {
      const read = jest.spyOn(service, 'uploadFileCols').mockResolvedValue({ msg: 1 });
      await expect(service.getUploadedFileCols({ cPath, nMasterid: USER })).rejects.toBeInstanceOf(BadRequestException);
      expect(read).not.toHaveBeenCalled();
    });
  });

  describe('uploadfiledata (POST /batch/uploadbatchfile)', () => {
    it('reads a file of a case the caller is a member of and writes it to that case', async () => {
      const read = jest.spyOn(service, 'readExceldata').mockResolvedValue({ data: [{ ID: 'x' }] });
      db.executeRef.mockResolvedValue({ success: true });
      await expect(service.uploadfiledata({ cPath: own('b.xlsx'), nCaseid: CASE, column: '', nMasterid: USER } as any))
        .resolves.toEqual({ msg: 1, value: 'Batch file uploaded' });
      expect(read).toHaveBeenCalledWith(path.resolve(assets, 'doc', `case${CASE}`, 'b.xlsx'));
      expect(db.executeRef).toHaveBeenCalledWith('batchfile_update', expect.objectContaining({ nCaseid: CASE }));
    });

    it.each([
      ['a file of another case', () => other('b.xlsx'), OTHER],
      ['a file of no case', () => 'doc/b.xlsx', CASE],
      // the file is the caller's, but the rows would be written into another case
      ['an own file sent with another nCaseid', () => own('b.xlsx'), OTHER],
    ])('refuses %s with 403, reads no file, writes nothing', async (_what, cPath, nCaseid) => {
      const read = jest.spyOn(service, 'readExceldata').mockResolvedValue({ data: [{ ID: 'x' }] });
      await expect(service.uploadfiledata({ cPath: cPath(), nCaseid, column: '', nMasterid: USER } as any))
        .rejects.toBeInstanceOf(ForbiddenException);
      expect(read).not.toHaveBeenCalled();
      expect(db.executeRef).not.toHaveBeenCalled();
    });

    it.each([['../../etc/passwd'], ['/etc/passwd'], ['a/../../x']])('refuses %p with 400, reads no file, writes nothing', async (cPath) => {
      const read = jest.spyOn(service, 'readExceldata').mockResolvedValue({ data: [{ ID: 'x' }] });
      await expect(service.uploadfiledata({ cPath, nCaseid: CASE, column: '', nMasterid: USER } as any)).rejects.toBeInstanceOf(BadRequestException);
      expect(read).not.toHaveBeenCalled();
      expect(db.executeRef).not.toHaveBeenCalled();
    });
  });
});
