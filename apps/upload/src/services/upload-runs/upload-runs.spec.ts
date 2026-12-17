import { UPLOAD_RUN_TTL_S, UploadBatchInfo, UploadRuns, uploadRunKey, zipFailWords } from './upload-runs';

// Upload plan 2026-12-17, section 6 (D4): one Admin > Processes run per upload batch (UploadMaster.nUPid), written
// through the existing et_process_* procedures (kind 'upload' is already allowed), so the user can close the upload
// page and still follow the server work. Nothing here may ever fail or slow an upload.

const UP = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const SECTION = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const FOLDER = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const USER = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const DOC = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const RUN = 'ffffffff-ffff-4fff-8fff-ffffffffffff';

type Call = { fn: string; p: Record<string, any> };

function fakeDb(opts: { startId?: string | null; fail?: boolean } = {}) {
  const calls: Call[] = [];
  return {
    calls,
    of: (fn: string) => calls.filter(c => c.fn === fn).map(c => c.p),
    async executeRef(fn: string, p: Record<string, any>) {
      calls.push({ fn, p });
      if (opts.fail) throw new Error('database down');
      if (fn === 'process_start') {
        return opts.startId === null
          ? { success: true, data: [[{ msg: -1, value: 'The request is not valid.' }]] }
          : { success: true, data: [[{ msg: 1, value: 'OK', nProcessid: opts.startId ?? RUN }]] };
      }
      return { success: true, data: [[{ msg: 1, value: 'OK', bCancel: false }]] };
    },
  };
}

function fakeStore(fail = false) {
  const data = new Map<string, string>();
  const ttl = new Map<string, number>();
  return {
    data, ttl,
    async get(k: string) {
      if (fail) throw new Error('redis down');
      return data.get(k) ?? null;
    },
    async set(k: string, v: string, s: number) {
      if (fail) throw new Error('redis down');
      data.set(k, v);
      ttl.set(k, s);
    },
  };
}

const INFO: UploadBatchInfo = { nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, cSection: 'Pleadings', cFolder: 'Exhibits' };

function setup(o: { lookup?: UploadBatchInfo | null; db?: ReturnType<typeof fakeDb>; store?: ReturnType<typeof fakeStore>; enabled?: boolean } = {}) {
  let clock = 1_000_000;
  const timers: { fn: () => void; at: number }[] = [];
  const db = o.db ?? fakeDb();
  const store = o.store ?? fakeStore();
  const lookup = jest.fn(async (_id: string) => (o.lookup === undefined ? INFO : o.lookup));
  const logs: string[] = [];
  const make = () => new UploadRuns(db, store, lookup, {
    enabled: o.enabled ?? true,
    now: () => clock,
    log: m => logs.push(m),
    setTimer: (fn, ms) => { const t = { fn, at: clock + ms }; timers.push(t); return t; },
    clearTimer: t => { const i = timers.indexOf(t as any); if (i >= 0) timers.splice(i, 1); },
  });
  const runs = make();
  const advance = async (ms: number) => {
    clock += ms;
    for (const t of timers.filter(x => x.at <= clock)) {
      timers.splice(timers.indexOf(t), 1);
      t.fn();
    }
    await runs.idle();
  };
  return { runs, db, store, lookup, logs, advance, make, timers, tick: (ms: number) => { clock += ms; } };
}

const sent = (identifier: string, name: string, extra: Record<string, unknown> = {}) => ({
  identifier, name, nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER, ...extra,
});

describe('UploadRuns: one Admin > Processes run per upload batch', () => {
  it('starts a running upload run when the page announces the batch, with case, section, folder, who and total', async () => {
    const { runs, db, store, lookup } = setup();
    await runs.batchStarted(UP, 3, USER);
    await runs.idle();
    expect(lookup).toHaveBeenCalledWith(UP);
    expect(db.of('process_start')).toEqual([expect.objectContaining({
      cKind: 'upload', nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER, nTotal: 3,
      cStatus: 'running', bCancellable: false, cScope: '3 files to Pleadings › Exhibits',
    })]);
    const snap = JSON.parse(store.data.get(uploadRunKey(UP))!);
    expect(snap).toMatchObject({ id: RUN, nUPid: UP, total: 3 });
    expect(store.ttl.get(uploadRunKey(UP))).toBe(UPLOAD_RUN_TTL_S);
    expect(UPLOAD_RUN_TTL_S).toBe(7 * 24 * 3600);
  });

  it('says "1 file to Pleadings" for one file in the section root', async () => {
    const { runs, db } = setup({ lookup: { ...INFO, nBundleid: null, cFolder: null } });
    await runs.batchStarted(UP, 1, USER);
    await runs.idle();
    expect(db.of('process_start')[0]).toMatchObject({ cScope: '1 file to Pleadings', nBundleid: null });
  });

  it('starts nothing for a batch the database does not know, or an id that is not an id', async () => {
    const { runs, db } = setup({ lookup: null });
    await runs.batchStarted(UP, 3, USER);
    await runs.batchStarted('../../x', 3, USER);
    await runs.fileStored('not-an-id', 'f1');
    await runs.idle();
    expect(db.calls).toEqual([]);
  });

  it('a second announcement of the same batch starts no second run; a larger total is written', async () => {
    const { runs, db } = setup();
    await runs.batchStarted(UP, 3, USER);
    await runs.batchStarted(UP, 5, USER);
    await runs.idle();
    expect(db.of('process_start')).toHaveLength(1);
    expect(db.of('process_update')).toEqual([expect.objectContaining({ nProcessid: RUN, cStatus: 'running', nTotal: 5 })]);
  });

  it('switched off (UPLOAD_PROCESS_RUNS_ENABLED=false): writes nothing at all', async () => {
    const { runs, db, store } = setup({ enabled: false });
    await runs.batchStarted(UP, 2, USER);
    await runs.fileSent(UP, sent('f1', 'A.pdf'));
    await runs.fileStored(UP, 'f1');
    await runs.idle();
    expect(db.calls).toEqual([]);
    expect(store.data.size).toBe(0);
  });

  it('finishes done when every file of the batch is saved, with the counts and a message', async () => {
    const { runs, db } = setup();
    await runs.batchStarted(UP, 2, USER);
    await runs.fileSent(UP, sent('f1', 'A.pdf'));
    await runs.fileSent(UP, sent('f2', 'B.pdf'));
    await runs.fileStored(UP, 'f1');
    await runs.fileStored(UP, 'f2');
    await runs.idle();
    const last = db.of('process_update').pop()!;
    expect(last).toMatchObject({ nProcessid: RUN, cStatus: 'done', nDone: 2, nFailed: 0, cMessage: '2 files saved.' });
  });

  it('a failed file becomes an item with its name and reason; the run ends partial', async () => {
    const { runs, db } = setup();
    await runs.batchStarted(UP, 2, USER);
    await runs.fileSent(UP, sent('f1', 'A.pdf'));
    await runs.fileSent(UP, sent('f2', 'Broken.pdf'));
    await runs.fileStored(UP, 'f1');
    await runs.fileFailed(UP, 'f2', 'The document could not be saved.', { nBundledetailid: DOC });
    await runs.idle();
    expect(db.of('process_item')).toEqual([{
      nProcessid: RUN, nBundledetailid: DOC, cName: 'Broken.pdf', cResult: 'failed', cReason: 'The document could not be saved.',
    }]);
    expect(db.of('process_update').pop()).toMatchObject({ cStatus: 'partial', nDone: 1, nFailed: 1, cMessage: '1 of 2 files saved; 1 failed.' });
  });

  it('counts each file once: a repeated outcome, or a failure after the file was saved, changes nothing', async () => {
    const { runs, db } = setup();
    await runs.batchStarted(UP, 3, USER);
    await runs.fileSent(UP, sent('f1', 'A.pdf'));
    await runs.fileSent(UP, sent('f1', 'A.pdf')); // complete-upload sent twice
    await runs.fileStored(UP, 'f1');
    await runs.fileStored(UP, 'f1');
    await runs.fileFailed(UP, 'f1', 'late failure');
    await runs.fileSent(UP, sent('f2', 'B.pdf'));
    await runs.fileFailed(UP, 'f2', 'first');
    await runs.fileFailed(UP, 'f2', 'second');
    await runs.fileStored(UP, 'f2');
    await runs.idle();
    expect(db.of('process_item')).toHaveLength(1);
    expect(db.of('process_item')[0]).toMatchObject({ cName: 'B.pdf', cReason: 'first' });
    expect(db.of('process_update').some(p => ['done', 'partial', 'failed'].includes(p.cStatus))).toBe(false);
    await runs.fileSent(UP, sent('f3', 'C.pdf'));
    await runs.fileStored(UP, 'f3');
    await runs.idle();
    expect(db.of('process_update').pop()).toMatchObject({ cStatus: 'partial', nDone: 2, nFailed: 1 });
  });

  it('all files failed: the run ends failed', async () => {
    const { runs, db } = setup();
    await runs.batchStarted(UP, 1, USER);
    await runs.fileSent(UP, sent('f1', 'A.pdf'));
    await runs.fileFailed(UP, 'f1', 'The file name or path is not safe.');
    await runs.idle();
    expect(db.of('process_update').pop()).toMatchObject({ cStatus: 'failed', nDone: 0, nFailed: 1, cMessage: 'No file saved; 1 failed.' });
  });

  it('shows the step it is on: receiving while files are still arriving', async () => {
    const { runs, db, advance } = setup();
    await runs.batchStarted(UP, 10, USER);
    for (let i = 1; i <= 6; i++) await runs.fileSent(UP, sent(`f${i}`, `F${i}.pdf`));
    await advance(2_500); // the trailing write carries the latest counts
    const p = db.of('process_update').pop()!;
    expect(p.cCurrent).toBe('Receiving files: 6 of 10 arrived');
    expect(p.jSummary).toMatchObject({ nUPid: UP, nSent: 6, bPageDone: false });
  });

  it('a ZIP: unpacking progress is the run progress; a ZIP that unpacks counts as one saved file', async () => {
    const { runs, db, tick } = setup();
    await runs.batchStarted(UP, 1, USER);
    await runs.fileSent(UP, sent('z1', 'Evidence.zip'));
    await runs.zipQueued(UP, 'z1');
    tick(5_000);
    await runs.zipProgress(UP, 'z1', { total: 5000, done: 1240, failed: 0 });
    await runs.idle();
    const p = db.of('process_update').pop()!;
    expect(p.cCurrent).toBe('Unpacking Evidence.zip: 1,240 of 5,000');
    expect(p.jSummary.jZips).toEqual([{ cName: 'Evidence.zip', cState: 'unpacking', nTotal: 5000, nDone: 1240, nFailed: 0 }]);
    await runs.zipFinished(UP, 'z1', true, undefined, { total: 5000, done: 5000, failed: 0 });
    await runs.idle();
    const end = db.of('process_update').pop()!;
    expect(end).toMatchObject({ cStatus: 'done', nDone: 1, nFailed: 0 });
    expect(end.jSummary.jZips[0]).toMatchObject({ cState: 'done', nDone: 5000 });
    expect(end.cMessage).toBe('1 file saved. Evidence.zip: 5,000 of 5,000 entries unpacked.');
  });

  it('a ZIP that cannot be unpacked is a failed file with the reason', async () => {
    const { runs, db } = setup();
    await runs.batchStarted(UP, 1, USER);
    await runs.fileSent(UP, sent('z1', 'Evidence.zip'));
    await runs.zipQueued(UP, 'z1');
    await runs.zipFinished(UP, 'z1', false, zipFailWords('ZIP archive could not be opened'));
    await runs.idle();
    expect(db.of('process_item')[0]).toMatchObject({ cName: 'Evidence.zip', cReason: 'The ZIP could not be opened.' });
    expect(db.of('process_update').pop()).toMatchObject({ cStatus: 'failed' });
  });

  it('zipFailWords says each known ZIP failure in plain words', () => {
    expect(zipFailWords('ZIP archive could not be opened')).toBe('The ZIP could not be opened.');
    expect(zipFailWords('ZIP archive contains no supported entries')).toBe('The ZIP holds no file that can be uploaded.');
    expect(zipFailWords('ZIP entries could not be extracted')).toBe('The ZIP could not be unpacked.');
    expect(zipFailWords(undefined)).toBe('The ZIP could not be unpacked.');
  });

  it('the page ends the batch with files it could not send: those count as failed and the run ends', async () => {
    const { runs, db } = setup();
    await runs.batchStarted(UP, 3, USER);
    await runs.fileSent(UP, sent('f1', 'A.pdf'));
    await runs.fileSent(UP, sent('f2', 'B.pdf'));
    await runs.fileStored(UP, 'f1');
    await runs.pageDone(UP, { nTotal: 3, nComplete: 2, nFailed: 1 });
    await runs.idle();
    expect(db.of('process_update').some(p => p.cStatus === 'partial')).toBe(false); // B.pdf still being saved
    await runs.fileStored(UP, 'f2');
    await runs.idle();
    expect(db.of('process_update').pop()).toMatchObject({
      cStatus: 'partial', nDone: 2, nFailed: 1, cMessage: '2 of 3 files saved; 1 failed. 1 file could not be sent from the upload page.',
    });
  });

  it('a complete-upload without an announced batch starts the run from the file (older page)', async () => {
    const { runs, db, lookup } = setup();
    await runs.fileSent(UP, sent('f1', 'A.pdf'));
    await runs.idle();
    expect(lookup).toHaveBeenCalledWith(UP);
    expect(db.of('process_start')).toEqual([expect.objectContaining({ cKind: 'upload', nCaseid: CASE, nMasterid: USER, nTotal: 1 })]);
  });

  it('after an upload app restart the run goes on from the saved snapshot: no second run', async () => {
    const s = setup();
    await s.runs.batchStarted(UP, 2, USER);
    await s.runs.fileSent(UP, sent('f1', 'A.pdf'));
    await s.runs.fileStored(UP, 'f1');
    await s.advance(3_000); // trailing write and snapshot
    const fresh = s.make();
    await fresh.fileSent(UP, sent('f2', 'B.pdf'));
    await fresh.fileStored(UP, 'f2');
    await fresh.idle();
    expect(s.db.of('process_start')).toHaveLength(1);
    expect(s.db.of('process_update').pop()).toMatchObject({ nProcessid: RUN, cStatus: 'done', nDone: 2 });
  });

  it('progress is written at most every 2 s; the latest counts follow with a trailing write', async () => {
    const { runs, db, advance } = setup();
    await runs.batchStarted(UP, 50, USER);
    await advance(2_500);
    const before = db.of('process_update').length;
    for (let i = 1; i <= 20; i++) await runs.fileSent(UP, sent(`f${i}`, `F${i}.pdf`));
    await runs.idle();
    expect(db.of('process_update').length - before).toBeLessThanOrEqual(1);
    await advance(2_500);
    expect(db.of('process_update').pop()!.jSummary).toMatchObject({ nSent: 20 });
  });

  it('chunks arriving keep a long single-file transfer from looking stalled: at most one write a minute', async () => {
    const { runs, db, tick } = setup();
    await runs.batchStarted(UP, 1, USER);
    await runs.idle();
    const before = db.of('process_update').length;
    runs.touch(UP);
    tick(30_000);
    runs.touch(UP);
    await runs.idle();
    expect(db.of('process_update').length).toBe(before);
    tick(31_000);
    runs.touch(UP);
    await runs.idle();
    expect(db.of('process_update').length).toBe(before + 1);
    runs.touch('not-an-id');
    runs.touch('22222222-2222-4222-8222-222222222222');
    await runs.idle();
  });

  it('never throws and never rejects when the database or Redis fails', async () => {
    const { runs, logs } = setup({ db: fakeDb({ fail: true }), store: fakeStore(true) });
    await expect(runs.batchStarted(UP, 2, USER)).resolves.toBeUndefined();
    await expect(runs.fileSent(UP, sent('f1', 'A.pdf'))).resolves.toBeUndefined();
    await expect(runs.fileFailed(UP, 'f1', 'x')).resolves.toBeUndefined();
    await expect(runs.zipProgress(UP, 'f1', { total: 1, done: 0, failed: 0 })).resolves.toBeUndefined();
    await expect(runs.pageDone(UP, { nTotal: 2, nComplete: 1, nFailed: 1 })).resolves.toBeUndefined();
    expect(() => runs.touch(UP)).not.toThrow();
    await expect(runs.idle()).resolves.toBeUndefined();
    expect(logs.length).toBeGreaterThan(0);
  });

  it('a lookup that throws starts no run and does not throw', async () => {
    const s = setup();
    s.lookup.mockRejectedValueOnce(new Error('pool exhausted'));
    await expect(s.runs.batchStarted(UP, 2, USER)).resolves.toBeUndefined();
    await s.runs.idle();
    expect(s.db.of('process_start')).toHaveLength(0);
  });

  it('a refused start leaves a run that writes nothing more', async () => {
    const { runs, db } = setup({ db: fakeDb({ startId: null }) });
    await runs.batchStarted(UP, 1, USER);
    await runs.fileSent(UP, sent('f1', 'A.pdf'));
    await runs.fileFailed(UP, 'f1', 'x');
    await runs.idle();
    expect(db.of('process_start')).toHaveLength(1);
    expect(db.of('process_update')).toHaveLength(0);
    expect(db.of('process_item')).toHaveLength(0);
  });

  it('records the server work chosen for the batch, for the screen', async () => {
    const { runs, db } = setup();
    await runs.batchStarted(UP, 1, USER);
    await runs.fileSent(UP, sent('f1', 'A.docx', { convert: true, ocr: true }));
    await runs.fileStored(UP, 'f1');
    await runs.idle();
    const end = db.of('process_update').pop()!;
    expect(end.jSummary).toMatchObject({ bConvert: true, bOcr: true });
    expect(end.cMessage).toBe('1 file saved. Conversion to PDF and OCR go on as their own work.');
  });
});
