import { Logger } from '@nestjs/common';
import * as os from 'os';
import * as path from 'path';
import { BatchService } from './batch.service';
import { KEY_CASE_ACCESS_SQL } from '@app/global/utility/filesystem/case-file-access';
import { CASE_ACCESS_ADMIN_SQL } from '@app/global/case-access';

/*
 * Task 26, class A (audit §4): GET batch/download and GET batch/uploadedfilecols (BatchModule, mounted by indexapi and
 * batchfile alike) already require a member of the case the file path names, or a platform admin (caseFileAccess,
 * KEY_CASE_ACCESS_SQL, unchanged: the download app reuses it). They now also run the access limit of that case
 * (assertCaseAccessLimit with the nCaseid caseFileAccess answers): an ended member gets the interceptor's 403
 * case_access_ended while CASE_ACCESS_ENFORCE is on and is served while it is off; a missing gate fails closed (503).
 */

const CASE = '11111111-2222-4333-8444-555555555555';
const MEMBER = '99999999-8888-4777-8666-555555555555';
const ENDED = '44444444-4444-4444-8444-444444444444';
const ADMIN = '22222222-2222-4222-8222-222222222222';
const STRANGER = '33333333-3333-4333-8333-333333333333';

describe('BatchService: batch files run the case access limit (Task 26, class A)', () => {
  const assets = path.join(os.tmpdir(), 'batch-assets-limit') + path.sep;
  const file = `doc/case${CASE}/Batch 1.xlsx`;
  const saved = process.env.CASE_ACCESS_ENFORCE;
  let rowQuery: jest.Mock;
  let gate: { check: jest.Mock };

  const build = (withGate = true) => {
    const config: any = { get: jest.fn(() => assets) };
    const log: any = { info: jest.fn(), error: jest.fn() };
    const service = new BatchService({ executeRef: jest.fn(), rowQuery } as any, { emit: jest.fn() } as any, log, {} as any, {} as any, config, withGate ? (gate as any) : undefined);
    // The spreadsheet read is not under test: answer one header row.
    jest.spyOn(service, 'uploadFileCols').mockResolvedValue({ msg: 1, data: ['A'] } as any);
    return service;
  };
  const mockRes = () => {
    const res: any = { headersSent: false };
    res.download = jest.fn();
    res.status = jest.fn(() => res);
    res.json = jest.fn(() => res);
    res.send = jest.fn(() => res);
    return res;
  };

  beforeEach(() => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    rowQuery = jest.fn(async (sql: string, params: any[]) => {
      if (sql === KEY_CASE_ACCESS_SQL) return { success: true, data: [{ bAllowed: [MEMBER, ENDED, ADMIN].includes(params[0]) && params[1] === CASE }] };
      if (sql === CASE_ACCESS_ADMIN_SQL) return { success: true, data: [{ bAdmin: params[0] === ADMIN }] };
      return { success: false };
    });
    gate = { check: jest.fn(async (caller: any, sources: any[]) => (caller.userId === ENDED ? { kind: 'ended', nCaseid: sources[0].nCaseid } : { kind: 'pass' })) };
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  describe('GET batch/download', () => {
    it('refuses an ended member with 403 case_access_ended and sends no file (switch on)', async () => {
      const res = mockRes();
      await build().downloadFile({ cPath: file, nMasterid: ENDED }, res);
      expect(res.download).not.toHaveBeenCalled();
      expect(res.status).toHaveBeenCalledWith(403);
      expect(res.json.mock.calls[0][0]).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE });
      expect(gate.check).toHaveBeenCalledWith({ userId: ENDED, isAdmin: false }, [{ nCaseid: CASE }]);
    });

    it('serves the ended member while the switch is off, and an active member / platform admin always', async () => {
      process.env.CASE_ACCESS_ENFORCE = 'false';
      let res = mockRes();
      await build().downloadFile({ cPath: file, nMasterid: ENDED }, res);
      expect(res.download).toHaveBeenCalledTimes(1);
      process.env.CASE_ACCESS_ENFORCE = 'true';
      for (const user of [MEMBER, ADMIN]) {
        res = mockRes();
        await build().downloadFile({ cPath: file, nMasterid: user }, res);
        expect(res.download).toHaveBeenCalledTimes(1);
      }
      expect(gate.check).toHaveBeenCalledTimes(1); // the member only; the admin passes on UserMaster.isAdmin
    });

    it('a non-member keeps the route\'s own 403 and the limit is not asked', async () => {
      const res = mockRes();
      await build().downloadFile({ cPath: file, nMasterid: STRANGER }, res);
      expect(res.status).toHaveBeenCalledWith(403);
      expect(res.json.mock.calls[0][0]).toEqual({ message: 'You are not permitted to download this file.' });
      expect(gate.check).not.toHaveBeenCalled();
    });

    it('fails closed (503) without the gate while the switch is on', async () => {
      const res = mockRes();
      await build(false).downloadFile({ cPath: file, nMasterid: MEMBER }, res);
      expect(res.download).not.toHaveBeenCalled();
      expect(res.status).toHaveBeenCalledWith(503);
    });
  });

  describe('GET batch/uploadedfilecols', () => {
    it('refuses an ended member with 403 case_access_ended before reading the file (switch on); serves them while off', async () => {
      const service = build();
      await expect(service.getUploadedFileCols({ cPath: file, nMasterid: ENDED } as any)).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
      expect(service.uploadFileCols).not.toHaveBeenCalled();
      process.env.CASE_ACCESS_ENFORCE = 'false';
      await expect(build().getUploadedFileCols({ cPath: file, nMasterid: ENDED } as any)).resolves.toEqual({ msg: 1, data: ['A'] });
    });

    it('serves an active member; a non-member keeps the route\'s 403 with no limit call; no gate is 503', async () => {
      await expect(build().getUploadedFileCols({ cPath: file, nMasterid: MEMBER } as any)).resolves.toEqual({ msg: 1, data: ['A'] });
      gate.check.mockClear();
      await expect(build().getUploadedFileCols({ cPath: file, nMasterid: STRANGER } as any)).rejects.toMatchObject({ status: 403 });
      expect(gate.check).not.toHaveBeenCalled();
      await expect(build(false).getUploadedFileCols({ cPath: file, nMasterid: MEMBER } as any)).rejects.toMatchObject({ status: 503 });
    });
  });
});
