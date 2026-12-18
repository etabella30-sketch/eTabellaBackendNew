/**
 * Upload records 2026-12-17, "Cancel remaining upload" (PLAN 5, D5; migration 17d), behind UPLOAD_RECORDS_ENABLED:
 *  - off: the route does not exist (404), nothing is asked of the database;
 *  - the request is checked like the other upload routes (case access with the batch and every file named, the access
 *    limit, the upload permission) before anything else; the procedure then checks starter / Case Admin / administrator;
 *  - no list: the batch's files not yet saved (and its ZIPs still unpacking) are chosen on the server, from that batch only;
 *  - et_upload_mark_ended marks the files cancelled (never a saved document); its refusal is 403, a failure 503;
 *  - a ZIP of the scope that is still unpacking gets a 'cancelled' audit row (step 'unpacking'): the unpacking stops at
 *    its next entry; the entries already saved stay;
 *  - the answer: counts (marked, already saved, already ended, other) and how many ZIPs were told to stop.
 */
jest.mock('../../auth/upload-access', () => ({
  ...jest.requireActual('../../auth/upload-access'),
  assertUploadCaseAccess: jest.fn(async () => undefined),
  assertUploadWithinLimit: jest.fn(async () => undefined),
}));
jest.mock('@app/global/utility/module-permission/module-permission', () => ({
  ...jest.requireActual('@app/global/utility/module-permission/module-permission'),
  assertUploadAllowed: jest.fn(async () => undefined),
}));

import { BadRequestException, ForbiddenException, NotFoundException, ServiceUnavailableException } from '@nestjs/common';
import { UploadCancelService } from './upload-cancel.service';
import { assertUploadCaseAccess, assertUploadWithinLimit } from '../../auth/upload-access';
import { assertUploadAllowed } from '@app/global/utility/module-permission/module-permission';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '33333333-3333-4333-8333-333333333333';
const UD1 = '44444444-4444-4444-8444-444444444444';
const UD2 = '55555555-5555-4555-8555-555555555555';
const ZIP = '66666666-6666-4666-8666-666666666666';
const JOB = '77777777-7777-4777-8777-777777777777';
const caller = { userId: USER } as any;

function setup(options: { enabled?: boolean; open?: string[]; unpacking?: { nUDid: string; nJobid: string }[]; answer?: any } = {}) {
  const db = {
    rowQuery: jest.fn(async (sql: string, _params: unknown[]) => {
      if (/"JobMaster"/.test(sql) && /unnest|ANY/.test(sql)) return { success: true, data: options.unpacking ?? [] };
      return { success: true, data: (options.open ?? []).map((nUDid) => ({ nUDid })) };
    }),
  };
  const records = {
    enabled: options.enabled ?? true,
    markEnded: jest.fn(async (..._args: any[]) => options.answer ?? { ok: true, nMarked: 2, nSaved: 1, nAlready: 0, nOther: 0 }),
    audit: jest.fn(async (..._args: any[]) => true),
  };
  const service = new UploadCancelService(db as any, {} as any, records as any);
  return { service, db, records };
}

describe('UploadCancelService.cancelRemaining', () => {
  beforeEach(() => jest.clearAllMocks());

  it('off: 404, nothing asked', async () => {
    const { service, db, records } = setup({ enabled: false });
    await expect(service.cancelRemaining({ nCaseid: CASE, nUPid: UP }, caller)).rejects.toBeInstanceOf(NotFoundException);
    expect(assertUploadCaseAccess).not.toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(records.markEnded).not.toHaveBeenCalled();
  });

  it('a malformed request: 400 before any check', async () => {
    const { service } = setup();
    for (const body of [
      { nCaseid: 'x', nUPid: UP },
      { nCaseid: CASE, nUPid: '' },
      { nCaseid: CASE, nUPid: UP, jUDids: ['not-a-uuid'] },
      { nCaseid: CASE, nUPid: UP, jUDids: [] },
      { nCaseid: CASE, nUPid: UP, jUDids: Array.from({ length: 5001 }, () => UD1) },
      { nCaseid: CASE, nUPid: UP, cSource: 'cleaner' },
      { nCaseid: CASE, nUPid: UP, cReason: 'x'.repeat(501) },
    ]) {
      await expect(service.cancelRemaining(body as any, caller)).rejects.toBeInstanceOf(BadRequestException);
    }
    expect(assertUploadCaseAccess).not.toHaveBeenCalled();
  });

  it('checks the case, the batch and every file named, the limit and the upload permission first', async () => {
    const { service, records } = setup();
    (assertUploadCaseAccess as jest.Mock).mockRejectedValueOnce(new ForbiddenException('You are not permitted to use this case'));
    await expect(service.cancelRemaining({ nCaseid: CASE, nUPid: UP, jUDids: [UD1, UD2] }, caller)).rejects.toBeInstanceOf(ForbiddenException);
    expect(assertUploadCaseAccess).toHaveBeenCalledWith(expect.anything(), USER, { nCaseid: CASE, nUPids: [UP], nUDids: [UD1, UD2] });
    expect(records.markEnded).not.toHaveBeenCalled();

    await service.cancelRemaining({ nCaseid: CASE, nUPid: UP, jUDids: [UD1, UD1.toUpperCase(), UD2] }, caller);
    expect(assertUploadWithinLimit).toHaveBeenCalledWith(expect.anything(), expect.anything(), USER, { nCaseid: CASE });
    expect(assertUploadAllowed).toHaveBeenCalledWith(expect.anything(), USER, CASE);
    expect(records.markEnded).toHaveBeenCalledWith({
      cEnd: 'cancelled', nCaseid: CASE, nUPid: UP, nMasterid: USER, cSource: 'upload-page', cReason: null, jUDids: [UD1, UD2],
    });
  });

  it('no list: the batch\'s unsaved files are chosen on the server, from that batch only (parameterised)', async () => {
    const { service, db, records } = setup({ open: [UD1, UD2] });
    const res = await service.cancelRemaining({ nCaseid: CASE, nUPid: UP, cReason: 'Wrong folder', cSource: 'processes' }, caller);
    expect(db.rowQuery.mock.calls[0][1]).toEqual([UP]);
    expect(db.rowQuery.mock.calls[0][0]).toMatch(/"UploadDetail"/);
    expect(records.markEnded).toHaveBeenCalledWith(expect.objectContaining({ jUDids: [UD1, UD2], cSource: 'processes', cReason: 'Wrong folder' }));
    expect(res).toEqual(expect.objectContaining({ msg: 1, nMarked: 2, nSaved: 1, nAlready: 0, nOther: 0, nUnpacking: 0 }));
  });

  it('nothing left to cancel: an answer of zeros, no procedure call', async () => {
    const { service, records } = setup({ open: [] });
    expect(await service.cancelRemaining({ nCaseid: CASE, nUPid: UP }, caller))
      .toEqual(expect.objectContaining({ msg: 1, nMarked: 0, nSaved: 0, nAlready: 0, nOther: 0, nUnpacking: 0 }));
    expect(records.markEnded).not.toHaveBeenCalled();
  });

  it('only a ZIP unpacking and a person the procedure refuses: 403, the unpacking is not stopped', async () => {
    const { service, records } = setup({ open: [], unpacking: [{ nUDid: ZIP, nJobid: JOB }], answer: { ok: false, refusal: 'Only the person who started this upload, a Case Admin or an administrator can cancel it.' } });
    await expect(service.cancelRemaining({ nCaseid: CASE, nUPid: UP }, caller)).rejects.toBeInstanceOf(ForbiddenException);
    expect(records.markEnded).toHaveBeenCalledWith(expect.objectContaining({ jUDids: [ZIP] }));
    expect(records.audit).not.toHaveBeenCalled();
  });

  it('the procedure\'s refusal is 403 with its words; a failure is 503', async () => {
    const refused = setup({ open: [UD1], answer: { ok: false, refusal: 'Only the person who started this upload, a Case Admin or an administrator can cancel it.' } });
    await expect(refused.service.cancelRemaining({ nCaseid: CASE, nUPid: UP }, caller))
      .rejects.toThrow('Only the person who started this upload, a Case Admin or an administrator can cancel it.');
    await expect(refused.service.cancelRemaining({ nCaseid: CASE, nUPid: UP }, caller)).rejects.toBeInstanceOf(ForbiddenException);
    const down = setup({ open: [UD1], answer: { ok: false, error: 'db down' } });
    await expect(down.service.cancelRemaining({ nCaseid: CASE, nUPid: UP }, caller)).rejects.toBeInstanceOf(ServiceUnavailableException);
  });

  it('a ZIP of the scope still unpacking is told to stop (audit "cancelled", step "unpacking"), after the procedure allowed it', async () => {
    const { service, db, records } = setup({ open: [UD1], unpacking: [{ nUDid: ZIP, nJobid: JOB }] });
    const res = await service.cancelRemaining({ nCaseid: CASE, nUPid: UP }, caller);
    // the ZIP (saved, 'C') goes to the procedure too: it decides who may cancel, and counts it as saved
    expect(records.markEnded).toHaveBeenCalledWith(expect.objectContaining({ jUDids: [UD1, ZIP] }));
    expect(records.markEnded.mock.invocationCallOrder[0]).toBeLessThan(records.audit.mock.invocationCallOrder[0]);
    const zipQuery = db.rowQuery.mock.calls.find((c) => /"JobMaster"/.test(c[0]) && /ANY|unnest/.test(c[0]));
    expect(zipQuery?.[1]).toEqual([UP, null]); // the whole batch: its ZIPs are saved ('C') while they unpack
    expect(records.audit).toHaveBeenCalledWith({ nCaseid: CASE, nUPid: UP },
      [{ cAction: 'cancelled', nUDid: ZIP, jDetails: { step: 'unpacking', nJobid: JOB, cReason: null } }],
      { nMasterid: USER, cSource: 'upload-page' });
    expect(res.nUnpacking).toBe(1);

    const named = setup({ unpacking: [] });
    await named.service.cancelRemaining({ nCaseid: CASE, nUPid: UP, jUDids: [ZIP] }, caller);
    const namedQuery = named.db.rowQuery.mock.calls.find((c) => /"JobMaster"/.test(c[0]));
    expect(namedQuery?.[1]).toEqual([UP, [ZIP]]);
  });
});
