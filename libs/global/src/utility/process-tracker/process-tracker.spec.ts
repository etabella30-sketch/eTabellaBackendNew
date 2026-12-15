import { ProcessTracker, finalStatus } from './process-tracker';

/** A fake DbService.executeRef: records the calls, answers like the et_process_* procedures. */
function fakeDb(answers: Partial<Record<string, Record<string, unknown> | Error>> = {}) {
  const calls: { fn: string; params: Record<string, unknown> }[] = [];
  return {
    calls,
    async executeRef(fn: string, params: Record<string, unknown>) {
      calls.push({ fn, params: { ...params } });
      const a = answers[fn];
      if (a instanceof Error) throw a;
      const row = a ?? (fn === 'process_start' ? { msg: 1, nProcessid: 'run-1' } : { msg: 1, bCancel: false });
      return { success: true, data: [[row]] };
    },
  };
}

describe('ProcessTracker', () => {
  let now = 0;
  const clock = () => now;
  beforeEach(() => { now = 1_000_000; });

  it('start writes the run and returns its id', async () => {
    const db = fakeDb();
    const run = await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c', nSectionid: 's', nMasterid: 'u', cScope: 'DA2', nTotal: 3 }, { now: clock });
    expect(run.id).toBe('run-1');
    expect(db.calls).toEqual([{ fn: 'process_start', params: { cKind: 'hyperlink', nCaseid: 'c', nSectionid: 's', nBundleid: null,
      nBundledetailid: null, cScope: 'DA2', nMasterid: 'u', nTotal: 3, cStatus: 'waiting', bCancellable: false } }]);
  });

  it('a run that can be stopped from Admin > Processes says so at start', async () => {
    const db = fakeDb();
    await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c', cancellable: true }, { now: clock });
    expect(db.calls[0].params['bCancellable']).toBe(true);
  });

  it('a start the database refuses gives a run that writes nothing and never throws', async () => {
    const db = fakeDb({ process_start: { msg: -1, value: 'The section is not in this case.' } });
    const run = await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c' }, { now: clock });
    expect(run.id).toBeNull();
    await run.running(5);
    await run.progress({ done: 1 });
    await run.itemFailed('f', 'a.pdf', 'x');
    await expect(run.finish()).resolves.toBe('done');
    expect(db.calls.map(c => c.fn)).toEqual(['process_start']);
  });

  it('a database error at start is swallowed (tracking must not stop the work)', async () => {
    const db = fakeDb({ process_start: new Error('db down') });
    const run = await ProcessTracker.start(db, { kind: 'pagination', nCaseid: 'c' }, { now: clock });
    expect(run.id).toBeNull();
  });

  it('running writes the status and the total at once', async () => {
    const db = fakeDb();
    const run = await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c' }, { now: clock });
    await run.running(40);
    expect(db.calls[1]).toEqual({ fn: 'process_update', params: { nProcessid: 'run-1', cStatus: 'running', nTotal: 40 } });
  });

  it('progress writes at most once every 2 seconds and keeps the latest counts for the next write', async () => {
    const db = fakeDb();
    const run = await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c' }, { now: clock });
    await run.running(10);
    now += 2500;
    await run.progress({ done: 1, current: 'a.pdf' });
    now += 500;
    await run.progress({ done: 2, current: 'b.pdf' });
    now += 500;
    await run.progress({ done: 3, failed: 1, current: 'c.pdf' });
    expect(db.calls.filter(c => c.fn === 'process_update')).toHaveLength(2);
    now += 1500;
    await run.progress({ done: 4, failed: 1, current: 'd.pdf', summary: { nLinks: 9 } });
    const updates = db.calls.filter(c => c.fn === 'process_update');
    expect(updates).toHaveLength(3);
    expect(updates[2].params).toEqual({ nProcessid: 'run-1', nDone: 4, nFailed: 1, nSkipped: 0, cCurrent: 'd.pdf', jSummary: { nLinks: 9 } });
  });

  it('progress answers true once a cancel has been asked for', async () => {
    const db = fakeDb({ process_update: { msg: 1, bCancel: true } });
    const run = await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c' }, { now: clock });
    now += 3000;
    expect(await run.progress({ done: 1 })).toBe(true);
    expect(run.cancelRequested).toBe(true);
  });

  it('itemFailed and itemSkipped write one item each', async () => {
    const db = fakeDb();
    const run = await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c' }, { now: clock });
    await run.itemFailed('f1', 'a.pdf', 'Could not read the file.');
    await run.itemSkipped('f2', 'scan.pdf', 'No text: needs OCR');
    expect(db.calls.slice(1)).toEqual([
      { fn: 'process_item', params: { nProcessid: 'run-1', nBundledetailid: 'f1', cName: 'a.pdf', cResult: 'failed', cReason: 'Could not read the file.' } },
      { fn: 'process_item', params: { nProcessid: 'run-1', nBundledetailid: 'f2', cName: 'scan.pdf', cResult: 'skipped', cReason: 'No text: needs OCR' } },
    ]);
  });

  it('finish flushes the last counts with the final status and a message', async () => {
    const db = fakeDb();
    const run = await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c' }, { now: clock });
    await run.running(3);
    now += 100;
    await run.progress({ done: 2, failed: 1, current: 'c.pdf' });
    const status = await run.finish({ message: '2 of 3 files linked, 1 failed' });
    expect(status).toBe('partial');
    expect(db.calls.at(-1)).toEqual({ fn: 'process_update', params: { nProcessid: 'run-1', cStatus: 'partial', nDone: 2, nFailed: 1,
      nSkipped: 0, cCurrent: '', cMessage: '2 of 3 files linked, 1 failed' } });
  });

  it('a database error during progress does not throw', async () => {
    const db = fakeDb({ process_update: new Error('timeout') });
    const run = await ProcessTracker.start(db, { kind: 'hyperlink', nCaseid: 'c' }, { now: clock });
    now += 3000;
    await expect(run.progress({ done: 1 })).resolves.toBe(false);
    await expect(run.finish()).resolves.toBe('done');
  });
});

describe('finalStatus', () => {
  it.each([
    [{ total: 3, done: 3, failed: 0, cancel: false }, 'done'],
    [{ total: 3, done: 2, failed: 1, cancel: false }, 'partial'],
    [{ total: 3, done: 0, failed: 3, cancel: false }, 'failed'],
    [{ total: 0, done: 0, failed: 0, cancel: false }, 'done'],
    [{ total: 3, done: 1, failed: 0, cancel: true }, 'cancelled'],
  ] as const)('%o -> %s', (c, want) => {
    expect(finalStatus(c.total, c.done, c.failed, c.cancel)).toBe(want);
  });
});
