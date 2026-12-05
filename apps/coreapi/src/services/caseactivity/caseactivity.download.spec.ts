import * as os from 'os';
import * as path from 'path';
import { CaseactivityService } from './caseactivity.service';
import { KEY_CASE_ACCESS_SQL } from '@app/global/utility/filesystem/case-file-access';

/**
 * GET /caseactivity/download?cPath= serves the Excel files the activity screens generate under
 * ASSETS (doc/case<id>/Pagination_<ts>.xlsx). A cPath that leaves ASSETS must be refused before any
 * file is read, and no error text or path may reach the client. Inside ASSETS the file must belong
 * to a case the caller is a member of (or the caller is a global admin): otherwise 403, no read.
 */
describe('CaseactivityService.downloadFile containment and case access', () => {
  const assets = path.join(os.tmpdir(), 'coreapi-assets') + path.sep;
  const CASE = '11111111-2222-4333-8444-555555555555';
  const OTHER = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';
  const USER = '99999999-8888-4777-8666-555555555555';
  const own = (name = 'Pagination_1.xlsx') => `doc/case${CASE}/${name}`;
  let service: CaseactivityService;
  let db: { rowQuery: jest.Mock };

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
    const config: any = { get: jest.fn((k: string) => (k === 'ASSETS' ? assets : undefined)) };
    db = { rowQuery: memberOf([CASE]) };
    service = new CaseactivityService(db as any, {} as any, config);
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });

  afterEach(() => jest.restoreAllMocks());

  it('serves a generated file of a case the caller is a member of', async () => {
    const res = mockRes();
    await service.downloadFile({ cPath: own(), nMasterid: USER }, res);
    expect(res.download).toHaveBeenCalledTimes(1);
    expect(res.download.mock.calls[0][0]).toBe(path.resolve(assets, 'doc', `case${CASE}`, 'Pagination_1.xlsx'));
    expect(res.status).not.toHaveBeenCalled();
    expect(db.rowQuery).toHaveBeenCalledWith(KEY_CASE_ACCESS_SQL, [USER, CASE, null]);
  });

  it('serves another case file to a global admin (the membership SQL answers true)', async () => {
    db.rowQuery = jest.fn(async () => ({ success: true, data: [{ bAllowed: true }] }));
    const res = mockRes();
    await service.downloadFile({ cPath: `doc/case${OTHER}/Pagination_1.xlsx`, nMasterid: USER }, res);
    expect(res.download).toHaveBeenCalledTimes(1);
  });

  it.each([
    ['a file of another case', `doc/case${OTHER}/Pagination_1.xlsx`],
    ['a climb into another case', `doc/case${CASE}/../case${OTHER}/Pagination_1.xlsx`],
    ['a file of no case', 'doc/Pagination_1.xlsx'],
    ['a top-level file', 'x.xlsx'],
  ])('refuses %s with 403 and reads no file', async (_what, cPath) => {
    const res = mockRes();
    await service.downloadFile({ cPath, nMasterid: USER }, res);
    expect(res.download).not.toHaveBeenCalled();
    expect(res.status).toHaveBeenCalledWith(403);
    expect(JSON.stringify(res.json.mock.calls[0]?.[0])).not.toContain('doc/');
  });

  it('refuses a non-member with 403', async () => {
    db.rowQuery = memberOf([]);
    const res = mockRes();
    await service.downloadFile({ cPath: own(), nMasterid: USER }, res);
    expect(res.download).not.toHaveBeenCalled();
    expect(res.status).toHaveBeenCalledWith(403);
  });

  it('answers a failed access lookup with a generic 500 and reads no file', async () => {
    db.rowQuery = jest.fn(async () => ({ success: false, error: 'relation does not exist' }));
    const res = mockRes();
    await service.downloadFile({ cPath: own(), nMasterid: USER }, res);
    expect(res.download).not.toHaveBeenCalled();
    expect(res.status).toHaveBeenCalledWith(500);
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
