import * as os from 'os';
import * as path from 'path';
import { CaseactivityService } from './caseactivity.service';

/**
 * GET /caseactivity/download?cPath= serves the Excel files the activity screens generate under
 * ASSETS (doc/case<id>/Pagination_<ts>.xlsx). A cPath that leaves ASSETS must be refused before any
 * file is read, and no error text or path may reach the client.
 */
describe('CaseactivityService.downloadFile path containment', () => {
  const assets = path.join(os.tmpdir(), 'coreapi-assets') + path.sep;
  let service: CaseactivityService;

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
    service = new CaseactivityService({} as any, {} as any, config);
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });

  afterEach(() => jest.restoreAllMocks());

  it('serves a generated file under ASSETS', () => {
    const res = mockRes();
    service.downloadFile({ cPath: 'doc/caseA/Pagination_1.xlsx' }, res);
    expect(res.download).toHaveBeenCalledTimes(1);
    expect(res.download.mock.calls[0][0]).toBe(path.resolve(assets, 'doc', 'caseA', 'Pagination_1.xlsx'));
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
