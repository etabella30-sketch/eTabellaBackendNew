/**
 * Upload redesign 2026-12-17 (PLAN sections 5, 6, 9 G1 / G4 / G9; migrations 17a, 17b, 17d): the upload app's writer of
 * the upload records. Everything is behind UPLOAD_RECORDS_ENABLED (default off: production has no such procedures yet):
 *  - off: nothing is asked of the database or Redis, whatever is called;
 *  - on: audit events and stored-file records go to et_upload_audit_add / et_upload_stored_add in lists of up to 5,000;
 *    a refusal or a failure is logged as a warning and never thrown (a record never fails an upload);
 *  - a stored file already recorded with another checksum is reported as a 'checksum_mismatch' audit event;
 *  - et_upload_mark_ended is called in lists of up to 20,000 and its counts are added up;
 *  - the upload file of an identifier is remembered in Redis for the cleaner (expiry needs the upload file id).
 */
import { UploadRecordsService, recordsEnabled, UPLOAD_RECORD_PREFIX } from './upload-records.service';

const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '33333333-3333-4333-8333-333333333333';
const UD = '44444444-4444-4444-8444-444444444444';
const DOC = '55555555-5555-4555-8555-555555555555';
const USER = '11111111-1111-4111-8111-111111111111';
const SHA = 'a'.repeat(64);

function setup(options: { enabled?: string; answer?: any; fails?: boolean; rows?: any[] } = {}) {
  const db = {
    executeRef: jest.fn(async (..._args: any[]) => {
      if (options.fails) throw new Error('db down');
      return options.answer ?? { success: true, data: [[{ msg: 1, value: 'OK' }]] };
    }),
    rowQuery: jest.fn(async (..._args: any[]) => ({ success: true, data: options.rows ?? [] })),
  };
  const store = new Map<string, string>();
  const redis = {
    setValue: jest.fn(async (key: string, value: string) => { store.set(key, value); }),
    getValue: jest.fn(async (key: string) => store.get(key) ?? null),
  };
  const logs = { info: jest.fn(), warn: jest.fn(), error: jest.fn() };
  const config = { get: jest.fn((key: string) => (key === 'UPLOAD_RECORDS_ENABLED' ? options.enabled : undefined)) };
  const service = new UploadRecordsService(config as any, db as any, redis as any, logs as any);
  return { service, db, redis, logs, store };
}

describe('recordsEnabled (UPLOAD_RECORDS_ENABLED)', () => {
  it('is on only for "true", in any case', () => {
    expect(recordsEnabled('true')).toBe(true);
    expect(recordsEnabled(' TRUE ')).toBe(true);
    expect(recordsEnabled(true)).toBe(true);
    for (const off of [undefined, null, '', 'false', '1', 'yes', 0, 1]) expect(recordsEnabled(off)).toBe(false);
  });
});

describe('UploadRecordsService with the switch off (production today)', () => {
  it('asks nothing of the database or Redis', async () => {
    const { service, db, redis } = setup();
    expect(service.enabled).toBe(false);
    expect(await service.audit({ nCaseid: CASE, nUPid: UP }, [{ cAction: 'uploaded' }], { cSource: 'upload-app' })).toBe(false);
    expect(await service.stored({ nCaseid: CASE, nUPid: UP }, [{ cRole: 'zip', cPath: 'doc/x.zip', nBytes: 1, cSha256: SHA }])).toBe(false);
    await service.remember('file_1', { nCaseid: CASE, nUPid: UP, nUDid: UD });
    expect(await service.recall('file_1')).toBeNull();
    expect(await service.endedStatus(UD)).toBeNull();
    service.later('test', async () => { throw new Error('never run'); });
    await service.flush();
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(redis.setValue).not.toHaveBeenCalled();
    expect(redis.getValue).not.toHaveBeenCalled();
  });
});

describe('UploadRecordsService with the switch on', () => {
  it('writes audit events through et_upload_audit_add, a person or the system, with the source given', async () => {
    const { service, db } = setup({ enabled: 'true' });
    const ok = await service.audit({ nCaseid: CASE, nUPid: UP },
      [{ cAction: 'uploaded', nUDid: UD, jDetails: { step: 'received' } }], { nMasterid: USER, cSource: 'upload-page' });
    expect(ok).toBe(true);
    expect(db.executeRef).toHaveBeenCalledWith('upload_audit_add', {
      nCaseid: CASE, nUPid: UP, nMasterid: USER, cSource: 'upload-page',
      jEvents: [{ cAction: 'uploaded', nUDid: UD, nBundledetailid: null, jDetails: { step: 'received' } }],
    });
  });

  it('sends at most 5,000 events per call', async () => {
    const { service, db } = setup({ enabled: 'true' });
    const events = Array.from({ length: 12001 }, () => ({ cAction: 'failed' as const }));
    expect(await service.audit({ nCaseid: CASE, nUPid: UP }, events, { cSource: 'upload-app' })).toBe(true);
    expect(db.executeRef).toHaveBeenCalledTimes(3);
    expect(db.executeRef.mock.calls.map((c) => c[1].jEvents.length)).toEqual([5000, 5000, 2001]);
    expect(db.executeRef.mock.calls[0][1].nMasterid).toBeNull();
  });

  it('never throws: a refusal or a failure is a warning and false', async () => {
    const refused = setup({ enabled: 'true', answer: { success: true, data: [[{ msg: -1, value: 'Case access required.' }]] } });
    await expect(refused.service.audit({ nCaseid: CASE }, [{ cAction: 'uploaded' }], { cSource: 'upload-app' })).resolves.toBe(false);
    expect(refused.logs.warn).toHaveBeenCalledWith(expect.stringContaining('Case access required.'), 'upload/records');

    const down = setup({ enabled: 'true', fails: true });
    await expect(down.service.audit({ nCaseid: CASE }, [{ cAction: 'uploaded' }], { cSource: 'upload-app' })).resolves.toBe(false);
    expect(down.logs.warn).toHaveBeenCalledWith(expect.stringContaining('db down'), 'upload/records');

    const failed = setup({ enabled: 'true', answer: { success: false, error: 'syntax' } });
    await expect(failed.service.stored({ nCaseid: CASE, nUPid: UP }, [{ cRole: 'zip', cPath: 'doc/x.zip', nBytes: 1, cSha256: SHA }])).resolves.toBe(false);
    expect(failed.logs.warn).toHaveBeenCalled();
  });

  it('records stored files through et_upload_stored_add', async () => {
    const { service, db } = setup({ enabled: 'true', answer: { success: true, data: [[{ msg: 1, nAdded: 1, nAlready: 0 }]] } });
    const ok = await service.stored({ nCaseid: CASE, nUPid: UP }, [
      { nUDid: UD, nBundledetailid: DOC, cRole: 'document', cPath: `doc/case${CASE}/a.pdf`, nBytes: 10, cSha256: SHA },
    ]);
    expect(ok).toBe(true);
    expect(db.executeRef).toHaveBeenCalledWith('upload_stored_add', {
      nCaseid: CASE, nUPid: UP,
      jFiles: [{ nUDid: UD, nBundledetailid: DOC, cRole: 'document', cPath: `doc/case${CASE}/a.pdf`, cVersion: null, nBytes: 10, cSha256: SHA }],
    });
  });

  it('reports a stored file recorded before with another checksum as checksum_mismatch', async () => {
    const { service, db } = setup({ enabled: 'true' });
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Already recorded with a different checksum, size or document: doc/x.pdf. Nothing was saved.' }]] });
    const ok = await service.stored({ nCaseid: CASE, nUPid: UP },
      [{ nUDid: UD, nBundledetailid: DOC, cRole: 'document', cPath: 'doc/x.pdf', nBytes: 3, cSha256: SHA }]);
    expect(ok).toBe(false);
    expect(db.executeRef).toHaveBeenLastCalledWith('upload_audit_add', expect.objectContaining({
      nCaseid: CASE, nUPid: UP, nMasterid: null, cSource: 'upload-app',
      jEvents: [expect.objectContaining({ cAction: 'checksum_mismatch', nUDid: UD, nBundledetailid: DOC,
        jDetails: expect.objectContaining({ cPath: 'doc/x.pdf', cSha256: SHA, nBytes: 3 }) })],
    }));
  });

  it('marks files ended in lists of up to 20,000 and adds the counts up', async () => {
    const { service, db } = setup({ enabled: 'true', answer: { success: true, data: [[{ msg: 1, value: 'x', nMarked: 2, nSaved: 1, nAlready: 0, nOther: 0 }]] } });
    const ids = Array.from({ length: 20001 }, () => UD);
    const answer = await service.markEnded({ cEnd: 'cancelled', nCaseid: CASE, nUPid: UP, nMasterid: USER, cSource: 'upload-page', cReason: 'r', jUDids: ids });
    expect(answer).toEqual({ ok: true, nMarked: 4, nSaved: 2, nAlready: 0, nOther: 0 });
    expect(db.executeRef).toHaveBeenCalledTimes(2);
    expect(db.executeRef.mock.calls[0][0]).toBe('upload_mark_ended');
    expect(db.executeRef.mock.calls[0][1]).toEqual({ cEnd: 'cancelled', nCaseid: CASE, nUPid: UP, nMasterid: USER, cSource: 'upload-page', cReason: 'r', jUDids: ids.slice(0, 20000) });
  });

  it('answers the procedure refusal of mark-ended, and a failure apart', async () => {
    const refused = setup({ enabled: 'true', answer: { success: true, data: [[{ msg: -1, value: 'Only the person who started this upload, a Case Admin or an administrator can cancel it.' }]] } });
    expect(await refused.service.markEnded({ cEnd: 'cancelled', nCaseid: CASE, nUPid: UP, nMasterid: USER, cSource: 'upload-page', jUDids: [UD] }))
      .toEqual({ ok: false, refusal: 'Only the person who started this upload, a Case Admin or an administrator can cancel it.' });
    const down = setup({ enabled: 'true', fails: true });
    expect(await down.service.markEnded({ cEnd: 'expired', nCaseid: CASE, nUPid: UP, cSource: 'cleaner', jUDids: [UD] }))
      .toEqual({ ok: false, error: expect.stringContaining('db down') });
  });

  it('remembers the upload file of an identifier in Redis (longer than the parts are kept) and reads it back', async () => {
    const { service, redis } = setup({ enabled: 'true' });
    await service.remember('file_1', { nCaseid: CASE, nUPid: UP, nUDid: UD });
    expect(redis.setValue).toHaveBeenCalledWith(`${UPLOAD_RECORD_PREFIX}file_1`, JSON.stringify({ c: CASE, up: UP, ud: UD }), 9 * 24 * 3600);
    expect(await service.recall('file_1')).toEqual({ nCaseid: CASE, nUPid: UP, nUDid: UD });
    expect(await service.recall('file_2')).toBeNull();
  });

  it('reads whether an upload file was cancelled or has expired (X / E), else null', async () => {
    const x = setup({ enabled: 'true', rows: [{ cStatus: 'X' }] });
    expect(await x.service.endedStatus(UD)).toBe('X');
    expect(x.db.rowQuery).toHaveBeenCalledWith(expect.stringContaining('"UploadDetail"'), [UD]);
    expect(await setup({ enabled: 'true', rows: [{ cStatus: 'E' }] }).service.endedStatus(UD)).toBe('E');
    expect(await setup({ enabled: 'true', rows: [{ cStatus: 'F' }] }).service.endedStatus(UD)).toBeNull();
    expect(await setup({ enabled: 'true', rows: [] }).service.endedStatus(UD)).toBeNull();
    expect(await setup({ enabled: 'true' }).service.endedStatus('not-a-uuid')).toBeNull();
  });

  it('reads the case of a batch from the database (parameterised), else null', async () => {
    const found = setup({ enabled: 'true', rows: [{ nCaseid: CASE }] });
    expect(await found.service.caseOfBatch(UP)).toBe(CASE);
    expect(found.db.rowQuery).toHaveBeenCalledWith(expect.stringContaining('"UploadMaster"'), [UP]);
    expect(await setup({ enabled: 'true', rows: [] }).service.caseOfBatch(UP)).toBeNull();
    const bad = setup({ enabled: 'true', rows: [{ nCaseid: CASE }] });
    expect(await bad.service.caseOfBatch("x' or 1=1")).toBeNull();
    expect(bad.db.rowQuery).not.toHaveBeenCalled();
    expect(await setup().service.caseOfBatch(UP)).toBeNull();
  });

  it('tells every listener a document was saved; a listener that fails is a warning, the others still run', async () => {
    const { service, logs } = setup({ enabled: 'true' });
    const seen: any[] = [];
    service.onSaved(async () => { throw new Error('listener down'); });
    service.onSaved(async (saved) => { seen.push(saved); });
    const saved = { nCaseid: CASE, nUPid: UP, nUDid: UD, nBundledetailid: DOC, nMasterid: USER, cPath: 'doc/x.pdf' };
    await service.afterSaved(saved);
    expect(seen).toEqual([saved]);
    expect(logs.warn).toHaveBeenCalledWith(expect.stringContaining('listener down'), 'upload/records');
    const off = setup();
    const never = jest.fn();
    off.service.onSaved(never);
    await off.service.afterSaved(saved);
    expect(never).not.toHaveBeenCalled();
  });

  it('marks the upload files of removed parts expired, one call per batch, source cleaner; unknown ones are logged', async () => {
    const UP2 = '66666666-6666-4666-8666-666666666666';
    const UD2 = '77777777-7777-4777-8777-777777777777';
    const UD3 = '88888888-8888-4888-8888-888888888888';
    const { service, db, logs } = setup({ enabled: 'true', answer: { success: true, data: [[{ msg: 1, nMarked: 1, nSaved: 0, nAlready: 0, nOther: 0 }]] } });
    await service.remember('id-a', { nCaseid: CASE, nUPid: UP, nUDid: UD });
    await service.remember('id-b', { nCaseid: CASE, nUPid: UP, nUDid: UD2 });
    await service.remember('id-c', { nCaseid: CASE, nUPid: UP2, nUDid: UD3 });
    await service.remember('id-d', { nCaseid: CASE, nUPid: UP2 });
    const marked = await service.markExpired(['id-a', 'id-b', 'id-c', 'id-d', 'id-unknown']);
    expect(marked).toBe(2);
    expect(db.executeRef).toHaveBeenCalledTimes(2);
    expect(db.executeRef).toHaveBeenCalledWith('upload_mark_ended', {
      cEnd: 'expired', nCaseid: CASE, nUPid: UP, nMasterid: null, cSource: 'cleaner',
      cReason: 'No part arrived for the retention period; the temporary parts were removed.', jUDids: [UD, UD2],
    });
    expect(db.executeRef).toHaveBeenCalledWith('upload_mark_ended', expect.objectContaining({ nUPid: UP2, jUDids: [UD3] }));
    expect(logs.info).toHaveBeenCalledWith(expect.stringContaining('2 upload(s) not marked'), 'upload/records');
    expect(await setup().service.markExpired(['id-a'])).toBe(0);
  });

  it('a ZIP\'s unpacking is cancelled when the audit log holds its "cancelled / unpacking" row (parameterised)', async () => {
    const yes = setup({ enabled: 'true', rows: [{ bCancelled: true }] });
    expect(await yes.service.unpackCancelled(UD)).toBe(true);
    expect(yes.db.rowQuery).toHaveBeenCalledWith(expect.stringMatching(/"UploadAudit"[\s\S]*'cancelled'[\s\S]*'unpacking'/), [UD]);
    expect(await setup({ enabled: 'true', rows: [{ bCancelled: false }] }).service.unpackCancelled(UD)).toBe(false);
    expect(await setup({ enabled: 'true', rows: [{ bCancelled: true }] }).service.unpackCancelled('detail-1')).toBe(false);
    expect(await setup({ rows: [{ bCancelled: true }] }).service.unpackCancelled(UD)).toBe(false);
  });

  it('runs work later without ever throwing, and flush() waits for it', async () => {
    const { service, logs } = setup({ enabled: 'true' });
    let done = false;
    service.later('ok', async () => { await new Promise((r) => setTimeout(r, 5)); done = true; });
    service.later('bad', async () => { throw new Error('boom'); });
    await service.flush();
    expect(done).toBe(true);
    expect(logs.warn).toHaveBeenCalledWith(expect.stringContaining('boom'), 'upload/records');
  });
});
