import { HttpException, Logger } from '@nestjs/common';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { ACTIVE_CASE_MEMBER_SQL } from '@app/permissions';
import { CaseactivityService } from './caseactivity.service';

// CaseactivityService.downloadFile with a fake express `res`: the branches an HTTP test cannot reach cleanly
// (a failure after the headers went out, a failed membership look-up, no verified caller, ASSETS not configured).

const MEMBER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const REL = `doc/case${CASE}/Pagination_1733300000000.xlsx`;

type DownloadCb = (err?: any) => void;

function fakeRes(onDownload: (res: any, cb: DownloadCb) => void = () => undefined) {
  const res: any = { headersSent: false };
  res.status = jest.fn(() => res);
  res.send = jest.fn(() => res);
  res.json = jest.fn(() => res);
  res.download = jest.fn((_p: string, _n: string, cb: DownloadCb) => onDownload(res, cb));
  return res;
}

async function refusal(promise: Promise<unknown>): Promise<{ status: number; body: unknown }> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof HttpException) return { status: error.getStatus(), body: error.getResponse() };
    throw error;
  }
  throw new Error('expected a refusal');
}

describe('CaseactivityService.downloadFile (fake res)', () => {
  let tmpRoot: string;
  let assets: string;
  let service: CaseactivityService;
  let rowQuery: jest.Mock;
  let check: jest.Mock;
  const call = (cPath: unknown, res: any, userId: unknown, isAdmin?: boolean) =>
    (service as any).downloadFile({ cPath }, res, userId, isAdmin) as Promise<void>;

  beforeAll(() => {
    tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'caseactivity-svc-'));
    assets = path.join(tmpRoot, 'assets') + path.sep;
  });
  afterAll(() => {
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  });
  beforeEach(() => {
    service = Object.create(CaseactivityService.prototype);
    rowQuery = jest.fn(async () => ({ success: true, data: [{ '?column?': 1 }] }));
    check = jest.fn(async () => ({ kind: 'pass' }));
    Object.assign(service, { db: { rowQuery }, gate: { check }, filepath: assets });
  });
  afterEach(() => jest.restoreAllMocks());

  it('asks membership with the bound parameters (case, verified caller) and serves the resolved path', async () => {
    const res = fakeRes();
    await call(REL, res, MEMBER, false);
    expect(rowQuery).toHaveBeenCalledWith(ACTIVE_CASE_MEMBER_SQL, [CASE, MEMBER]);
    expect(res.download).toHaveBeenCalledWith(path.resolve(assets, REL), 'Pagination_1733300000000.xlsx', expect.any(Function));
  });

  it('does not write a second reply when the download fails after the headers went out', async () => {
    const res = fakeRes((r, cb) => {
      r.headersSent = true;
      cb(Object.assign(new Error('Request aborted'), { code: 'ECONNABORTED' }));
    });
    await call(REL, res, MEMBER, false);
    expect(res.download).toHaveBeenCalledTimes(1);
    expect(res.status).not.toHaveBeenCalled();
    expect(res.send).not.toHaveBeenCalled();
    expect(res.json).not.toHaveBeenCalled();
  });

  it('logs a failed download without the absolute path or the error text', async () => {
    const warn = jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
    const error = jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    const full = path.resolve(assets, REL);
    const res = fakeRes((_r, cb) => cb(Object.assign(new Error(`EACCES: permission denied, open '${full}'`), { code: 'EACCES' })));
    await call(REL, res, MEMBER, false);
    const logged = [...warn.mock.calls, ...error.mock.calls].map((args) => args.map(String).join(' ')).join('\n');
    expect(logged).toContain('EACCES');
    expect(logged).not.toContain(tmpRoot);
    expect(logged).not.toContain('permission denied');
    expect(res.status).toHaveBeenCalledWith(500);
    expect(res.send).toHaveBeenCalledWith({ msg: -1, value: 'Could not download the file.' });
  });

  it.each([
    ['answers no result', async () => ({ success: false, error: 'connection refused' })],
    ['throws', async () => { throw new Error('connection refused'); }],
  ])('fails closed when the membership look-up %s: 500, no body detail, nothing served', async (_label, impl) => {
    rowQuery.mockImplementation(impl);
    const res = fakeRes();
    const out = await refusal(call(REL, res, MEMBER, false));
    expect(out).toEqual({ status: 500, body: { msg: -1, value: 'Could not check access to this file.' } });
    expect(JSON.stringify(out.body)).not.toContain('connection refused');
    expect(res.download).not.toHaveBeenCalled();
    expect(check).not.toHaveBeenCalled();
  });

  it.each([
    ['no caller', undefined],
    ['a caller id that is not a uuid', 'not-a-uuid'],
  ])('refuses with 403 when there is %s, without a look-up', async (_label, userId) => {
    const res = fakeRes();
    expect(await refusal(call(REL, res, userId, undefined))).toEqual({ status: 403, body: { msg: -1, value: 'Case access required' } });
    expect(rowQuery).not.toHaveBeenCalled();
    expect(res.download).not.toHaveBeenCalled();
  });

  it('still requires membership when the middleware left no admin answer', async () => {
    rowQuery.mockImplementation(async () => ({ success: true, data: [] }));
    const res = fakeRes();
    expect(await refusal(call(REL, res, MEMBER, undefined))).toEqual({ status: 403, body: { msg: -1, value: 'Case access required' } });
    expect(rowQuery).toHaveBeenCalledWith(ACTIVE_CASE_MEMBER_SQL, [CASE, MEMBER]);
    expect(res.download).not.toHaveBeenCalled();
  });

  it('refuses an invalid path with 400 before any look-up or file access', async () => {
    const res = fakeRes();
    expect(await refusal(call('../../etc/passwd', res, MEMBER, true))).toEqual({ status: 400, body: { msg: -1, value: 'Invalid file.' } });
    expect(rowQuery).not.toHaveBeenCalled();
    expect(check).not.toHaveBeenCalled();
    expect(res.download).not.toHaveBeenCalled();
  });

  it('answers the generic 500 and serves nothing when ASSETS is not configured', async () => {
    Object.assign(service, { filepath: undefined });
    const res = fakeRes();
    expect(await refusal(call(REL, res, MEMBER, false))).toEqual({ status: 500, body: { msg: -1, value: 'Could not download the file.' } });
    expect(res.download).not.toHaveBeenCalled();
  });
});
