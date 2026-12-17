/**
 * Upload redesign 2026-12-17, upload records on the upload routes (PLAN 5, 9 G4; migrations 17a / 17d), behind
 * UPLOAD_RECORDS_ENABLED:
 *  - off (or no records service at all): /status, complete-upload and set-upload-status ask exactly what they asked
 *    before, and no record is written;
 *  - on: /status may name the upload file (nUDid): it must be in the batch and the case (same access check as the
 *    batch), and is remembered for the cleaner; a file that was cancelled or has expired is refused (409) at /status
 *    and at complete-upload, before anything is claimed or queued;
 *  - on: an accepted complete-upload is recorded once ('uploaded', step 'received'), a batch announced by
 *    set-upload-status once per call ('uploaded', step 'batch_started'); neither is awaited by the upload.
 */
jest.mock('../../auth/upload-access', () => ({
  ...jest.requireActual('../../auth/upload-access'),
  assertUploadCaseAccess: jest.fn(async () => undefined),
  assertUploadWithinLimit: jest.fn(async () => undefined),
  assertCanUseUploadJobs: jest.fn(async () => undefined),
  assertUploadJobsAccess: jest.fn(async () => undefined),
}));
jest.mock('@app/global/utility/module-permission/module-permission', () => ({
  ...jest.requireActual('@app/global/utility/module-permission/module-permission'),
  assertUploadAllowed: jest.fn(async () => undefined),
}));

import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { ConflictException } from '@nestjs/common';
import { ChunksUploadService } from './chunks-upload.service';
import { assertUploadCaseAccess } from '../../auth/upload-access';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '33333333-3333-4333-8333-333333333333';
const UD = '44444444-4444-4444-8444-444444444444';
const ID = 'file_0a1b2c3d4e5f.PDF_5b0c6a9e-1d2f-4a3b-8c4d-5e6f7a8b9c0d';
const NAME = 'file_0a1b2c3d4e5f';
const PATH = `doc/case${CASE}/${NAME}.PDF`;
const DIR = `assets/upload-chunks/${ID}`;
const caller = { userId: USER } as any;

function body(): any {
  return { identifier: ID, nUPid: UP, nUDid: UD, nCaseid: CASE, name: NAME, filetype: 'PDF', totalChunks: 3, filesize: 10, cFilename: 'big.pdf' };
}

function fakeRecords(enabled: boolean, ended: 'X' | 'E' | null = null) {
  const jobs: Promise<unknown>[] = [];
  return {
    enabled,
    later: jest.fn((_what: string, work: () => Promise<unknown>) => { if (enabled) jobs.push(work()); }),
    audit: jest.fn(async (..._args: any[]) => true),
    remember: jest.fn(async (..._args: any[]) => undefined),
    endedStatus: jest.fn(async (..._args: any[]) => ended),
    caseOfBatch: jest.fn(async (..._args: any[]) => CASE),
    flush: async () => { await Promise.all(jobs); },
  };
}

function setup(records?: ReturnType<typeof fakeRecords>) {
  const store = new Map<string, string>();
  store.set(`upload-owner/${ID}`, JSON.stringify({ u: USER, c: CASE, p: PATH }));
  let claimed = false;
  const redis = {
    getValue: jest.fn(async (key: string) => store.get(key) ?? null),
    setValue: jest.fn(async (key: string, value: string) => { store.set(key, value); }),
    getMaxFromList: jest.fn(async () => -1),
    setValueIfAbsent: jest.fn(async () => { if (claimed) return false; claimed = true; return true; }),
    deleteValue: jest.fn(async () => undefined),
    deleteChunks: jest.fn(async () => undefined),
    countInc: jest.fn(async () => 1),
  };
  const queue = () => ({ on: jest.fn(), add: jest.fn(async (..._args: any[]) => ({ id: 'j1' })) });
  const sequenceMerge = queue();
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const config = { get: (k: string) => ({ ASSETS: './assets/' } as Record<string, string>)[k] };
  const service = new ChunksUploadService(
    { tempChunkPath: 'assets/upload-chunks', redisKey: 'chunk/' } as any, redis as any, logs as any,
    queue() as any, sequenceMerge as any, queue() as any, queue() as any,
    config as any, { emit: jest.fn() } as any, {} as any, {} as any, {} as any,
    undefined /* Admin > Processes runs */, ...(records ? [records as any] : []),
  );
  return { service, redis, sequenceMerge };
}

function holdParts() {
  fs.mkdirSync(DIR, { recursive: true });
  ['aaaa', 'bbbb', 'cc'].forEach((t, n) => fs.writeFileSync(path.join(DIR, String(n)), t));
}

describe('upload records on /status, complete-upload and set-upload-status', () => {
  let home: string;
  let work: string;
  beforeAll(() => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    home = process.cwd();
  });
  afterAll(() => jest.restoreAllMocks());
  beforeEach(() => {
    (assertUploadCaseAccess as jest.Mock).mockClear();
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-records-'));
    process.chdir(work);
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  describe('switch off', () => {
    for (const [label, records] of [['no records service', undefined], ['records off', 'off']] as const) {
      it(`${label}: /status checks and answers exactly as before, even when it names the upload file`, async () => {
        const fake = records ? fakeRecords(false) : undefined;
        const { service } = setup(fake);
        const res = await service.checkExistingChunks(ID, UP, CASE, PATH, '3', caller, UD);
        expect(res).toEqual({ max: 0, msg: 1, parts: [] });
        expect(assertUploadCaseAccess).toHaveBeenCalledWith(expect.anything(), USER, { nCaseid: CASE, nUPids: [UP] });
        if (fake) {
          expect(fake.endedStatus).not.toHaveBeenCalled();
          expect(fake.remember).not.toHaveBeenCalled();
        }
      });

      it(`${label}: complete-upload queues the join as before and records nothing`, async () => {
        const fake = records ? fakeRecords(false) : undefined;
        const { service, sequenceMerge } = setup(fake);
        holdParts();
        await expect(service.completeUpload(body(), caller)).resolves.toEqual({ msg: 1, value: 'Merge started...' });
        expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
        expect(sequenceMerge.add.mock.calls[0][0]).not.toHaveProperty('records');
        if (fake) {
          expect(fake.endedStatus).not.toHaveBeenCalled();
          expect(fake.audit).not.toHaveBeenCalled();
          expect(fake.later).not.toHaveBeenCalled();
        }
      });

      it(`${label}: set-upload-status writes no record`, async () => {
        const fake = records ? fakeRecords(false) : undefined;
        const { service } = setup(fake);
        await expect(service.setUploadStatus({ nUPid: UP, nTotal: 4 } as any, caller)).resolves.toEqual({ msg: 1 });
        if (fake) expect(fake.later).not.toHaveBeenCalled();
      });
    }
  });

  describe('switch on', () => {
    it('/status with the upload file: checked to be in the batch and case, remembered for the cleaner', async () => {
      const fake = fakeRecords(true);
      const { service } = setup(fake);
      const res = await service.checkExistingChunks(ID, UP, CASE, PATH, '3', caller, UD);
      expect(res).toEqual({ max: 0, msg: 1, parts: [] });
      expect(assertUploadCaseAccess).toHaveBeenCalledWith(expect.anything(), USER, { nCaseid: CASE, nUPids: [UP], nUDids: [UD] });
      await fake.flush();
      expect(fake.remember).toHaveBeenCalledWith(ID, { nCaseid: CASE, nUPid: UP, nUDid: UD });
    });

    it('/status without the upload file: as before (nothing to remember)', async () => {
      const fake = fakeRecords(true);
      const { service } = setup(fake);
      await service.checkExistingChunks(ID, UP, CASE, PATH, '3', caller);
      expect(assertUploadCaseAccess).toHaveBeenCalledWith(expect.anything(), USER, { nCaseid: CASE, nUPids: [UP] });
      expect(fake.remember).not.toHaveBeenCalled();
    });

    it('/status of a cancelled file: 409, the upload is not claimed', async () => {
      const fake = fakeRecords(true, 'X');
      const { service, redis } = setup(fake);
      await expect(service.checkExistingChunks(ID, UP, CASE, PATH, '3', caller, UD)).rejects.toBeInstanceOf(ConflictException);
      expect(redis.setValue).not.toHaveBeenCalled();
    });

    it('complete-upload of a cancelled or expired file: 409, nothing claimed, queued or counted', async () => {
      for (const ended of ['X', 'E'] as const) {
        const fake = fakeRecords(true, ended);
        const { service, redis, sequenceMerge } = setup(fake);
        holdParts();
        await expect(service.completeUpload(body(), caller)).rejects.toBeInstanceOf(ConflictException);
        expect(redis.setValueIfAbsent).not.toHaveBeenCalled();
        expect(sequenceMerge.add).not.toHaveBeenCalled();
        expect(redis.countInc).not.toHaveBeenCalled();
      }
    });

    it('an accepted complete-upload is recorded once, as the person, from the upload page', async () => {
      const fake = fakeRecords(true);
      const { service, sequenceMerge } = setup(fake);
      holdParts();
      await expect(service.completeUpload(body(), caller)).resolves.toEqual({ msg: 1, value: 'Merge started...' });
      await expect(service.completeUpload(body(), caller)).resolves.toEqual(expect.objectContaining({ msg: 1 }));
      await fake.flush();
      expect(sequenceMerge.add).toHaveBeenCalledTimes(1);
      expect(fake.audit).toHaveBeenCalledTimes(1);
      expect(fake.audit).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UP },
        [{ cAction: 'uploaded', nUDid: UD, jDetails: { step: 'received', cName: 'big.pdf', nBytes: 10, nParts: 3 } }],
        { nMasterid: USER, cSource: 'upload-page' });
      expect(fake.remember).toHaveBeenCalledWith(ID, { nCaseid: CASE, nUPid: UP, nUDid: UD });
    });

    it('set-upload-status records the batch as started, in its own case', async () => {
      const fake = fakeRecords(true);
      const { service } = setup(fake);
      await expect(service.setUploadStatus({ nUPid: UP, nTotal: 4 } as any, caller)).resolves.toEqual({ msg: 1 });
      await fake.flush();
      expect(fake.caseOfBatch).toHaveBeenCalledWith(UP);
      expect(fake.audit).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UP },
        [{ cAction: 'uploaded', jDetails: { step: 'batch_started', nTotal: 4 } }], { nMasterid: USER, cSource: 'upload-page' });
    });
  });
});
