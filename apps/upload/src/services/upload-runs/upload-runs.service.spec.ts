import { UPLOAD_BATCH_SQL, UploadRunsService, redisRunStore, uploadBatchLookup, uploadRunsEnabled } from './upload-runs.service';

// The upload app's wiring of UploadRuns: the switch, the read-only batch lookup and the Redis store.

const UP = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const USER = '22222222-2222-4222-8222-222222222222';

describe('UPLOAD_PROCESS_RUNS_ENABLED', () => {
  it('is on unless set to false, 0, off or no', () => {
    for (const v of [undefined, null, '', 'true', '1', 'on', 'yes', 'TRUE']) expect(uploadRunsEnabled(v)).toBe(true);
    for (const v of ['false', '0', 'off', 'no', ' FALSE ', 'Off']) expect(uploadRunsEnabled(v)).toBe(false);
  });
});

describe('uploadBatchLookup', () => {
  it('reads the batch with one parameterised SELECT (no write) and maps the row', async () => {
    const db = { rowQuery: jest.fn(async () => ({ success: true, data: [{ nCaseid: CASE, nSectionid: null, nBundleid: null, cSection: 'Pleadings', cFolder: null }] })) };
    await expect(uploadBatchLookup(db as any)(UP)).resolves.toEqual({ nCaseid: CASE, nSectionid: null, nBundleid: null, cSection: 'Pleadings', cFolder: null });
    expect(db.rowQuery).toHaveBeenCalledWith(UPLOAD_BATCH_SQL, [UP]);
    expect(UPLOAD_BATCH_SQL.trim().toUpperCase().startsWith('SELECT')).toBe(true);
    expect(UPLOAD_BATCH_SQL).not.toMatch(/\b(INSERT|UPDATE|DELETE|TRUNCATE|DROP|ALTER)\b/i);
  });

  it('no row: null; a failed read throws (UploadRuns logs it and starts no run)', async () => {
    await expect(uploadBatchLookup({ rowQuery: jest.fn(async () => ({ success: true, data: [] })) } as any)(UP)).resolves.toBeNull();
    await expect(uploadBatchLookup({ rowQuery: jest.fn(async () => ({ success: false, error: 'down' })) } as any)(UP)).rejects.toThrow('down');
  });
});

describe('redisRunStore', () => {
  it('reads with getValue and writes with one SET carrying the TTL', async () => {
    const redis = { getValue: jest.fn(async () => '{"v":1}'), setValueEx: jest.fn(async () => undefined) };
    const store = redisRunStore(redis as any);
    await expect(store.get('upload-run/x')).resolves.toBe('{"v":1}');
    await store.set('upload-run/x', '{}', 60);
    expect(redis.setValueEx).toHaveBeenCalledWith('upload-run/x', '{}', 60);
    redis.getValue.mockResolvedValueOnce(undefined as any);
    await expect(store.get('upload-run/y')).resolves.toBeNull();
  });
});

describe('UploadRunsService', () => {
  it('switched off by UPLOAD_PROCESS_RUNS_ENABLED=false: no database or Redis call', async () => {
    const db = { rowQuery: jest.fn(), executeRef: jest.fn() };
    const redis = { getValue: jest.fn(), setValueEx: jest.fn() };
    const svc = new UploadRunsService(db as any, redis as any, { get: () => 'false' } as any);
    await svc.batchStarted(UP, 2, USER);
    await svc.idle();
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(redis.getValue).not.toHaveBeenCalled();
  });

  it('on by default: the batch is read and an upload run started', async () => {
    const db = {
      rowQuery: jest.fn(async () => ({ success: true, data: [{ nCaseid: CASE, nSectionid: null, nBundleid: null, cSection: 'Pleadings', cFolder: null }] })),
      executeRef: jest.fn(async () => ({ success: true, data: [[{ msg: 1, nProcessid: '33333333-3333-4333-8333-333333333333' }]] })),
    };
    const redis = { getValue: jest.fn(async () => null), setValueEx: jest.fn(async () => undefined) };
    const svc = new UploadRunsService(db as any, redis as any, { get: () => undefined } as any);
    await svc.batchStarted(UP, 2, USER);
    await svc.idle();
    expect(db.executeRef).toHaveBeenCalledWith('process_start', expect.objectContaining({ cKind: 'upload', nCaseid: CASE, nTotal: 2, nMasterid: USER }));
    expect(redis.setValueEx).toHaveBeenCalledWith(`upload-run/${UP}`, expect.any(String), 7 * 24 * 3600);
  });
});
