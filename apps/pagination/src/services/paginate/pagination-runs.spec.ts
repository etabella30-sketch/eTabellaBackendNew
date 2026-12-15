import { PaginationRuns, paginationFailWords } from './pagination-runs';

function fakeDb() {
  const calls: { fn: string; params: Record<string, unknown> }[] = [];
  let n = 0;
  return {
    calls,
    async executeRef(fn: string, params: Record<string, unknown>) {
      calls.push({ fn, params: { ...params } });
      if (fn === 'process_start') return { success: true, data: [[{ msg: 1, nProcessid: `run-${++n}` }]] };
      return { success: true, data: [[{ msg: 1, bCancel: false }]] };
    },
  };
}

const updates = (db: ReturnType<typeof fakeDb>, id: string) =>
  db.calls.filter(c => c.fn === 'process_update' && c.params['nProcessid'] === id).map(c => c.params);

describe('PaginationRuns (Admin > Processes, pagination)', () => {
  let now = 0;
  const opts = () => ({ now: () => now, log: () => undefined });
  beforeEach(() => { now = 1_000_000; });

  it('begin writes a running pagination run that Admin > Processes cannot cancel (pagination keeps its own Stop)', async () => {
    const db = fakeDb();
    const runs = new PaginationRuns(db, opts());
    await runs.begin({ nPtaskid: 't1', nCaseid: 'c', nSectionid: 's', nMasterid: 'u', total: 3 });
    expect(db.calls[0]).toEqual({ fn: 'process_start', params: expect.objectContaining({
      cKind: 'pagination', nCaseid: 'c', nSectionid: 's', nMasterid: 'u', nTotal: 3, cStatus: 'running', bCancellable: false,
    }) });
  });

  it('begin twice for one task writes one run', async () => {
    const db = fakeDb();
    const runs = new PaginationRuns(db, opts());
    await runs.begin({ nPtaskid: 't1', nCaseid: 'c', total: 3 });
    await runs.begin({ nPtaskid: 't1', nCaseid: 'c', total: 3 });
    expect(db.calls.filter(c => c.fn === 'process_start')).toHaveLength(1);
  });

  it('counts each file, names a failed one by its tab with the reason in words, and finishes when all are handled', async () => {
    const db = fakeDb();
    const runs = new PaginationRuns(db, opts());
    await runs.begin({ nPtaskid: 't1', nCaseid: 'c', total: 3 });
    await runs.file('t1', 'C', { nID: 'f1', cTab: 'A1', cPath: 'case/x/a1.pdf' });
    await runs.file('t1', 'F', { nID: 'f2', cTab: 'A2', cPath: 'case/x/a2.pdf' }, 'stamp-failed');
    expect(db.calls).toContainEqual({ fn: 'process_item', params: { nProcessid: 'run-1', nBundledetailid: 'f2', cName: 'Tab A2',
      cResult: 'failed', cReason: 'The page numbers could not be stamped.' } });
    await runs.file('t1', 'C', { nID: 'f3', cTab: '', cPath: 'case/x/scan 3.pdf' });
    const last = updates(db, 'run-1').at(-1)!;
    expect(last).toEqual(expect.objectContaining({ cStatus: 'partial', nDone: 2, nFailed: 1 }));
    expect(runs.size).toBe(0);
  });

  it('a task merged into another one keeps its own run and counts', async () => {
    const db = fakeDb();
    const runs = new PaginationRuns(db, opts());
    await runs.begin({ nPtaskid: 't1', nCaseid: 'c', total: 1 });
    await runs.begin({ nPtaskid: 't2', nCaseid: 'c', total: 1 });
    await runs.file('t2', 'C', { nID: 'f9', cTab: 'B1' });
    expect(updates(db, 'run-2').at(-1)).toEqual(expect.objectContaining({ cStatus: 'done', nDone: 1 }));
    expect(updates(db, 'run-1')).toHaveLength(0);
  });

  it('a file of a task with no run (started before this version) is ignored', async () => {
    const db = fakeDb();
    const runs = new PaginationRuns(db, opts());
    await runs.file('old', 'C', { nID: 'f1' });
    expect(db.calls).toHaveLength(0);
  });

  it('stopped (the Documents page Stop) ends the run as cancelled', async () => {
    const db = fakeDb();
    const runs = new PaginationRuns(db, opts());
    await runs.begin({ nPtaskid: 't1', nCaseid: 'c', total: 5 });
    await runs.file('t1', 'C', { nID: 'f1', cTab: 'A1' });
    await runs.stopped('t1');
    expect(updates(db, 'run-1').at(-1)).toEqual(expect.objectContaining({ cStatus: 'cancelled', nDone: 1, cMessage: 'Stopped.' }));
    expect(runs.size).toBe(0);
  });

  it('failed ends the run as failed with the message', async () => {
    const db = fakeDb();
    const runs = new PaginationRuns(db, opts());
    await runs.begin({ nPtaskid: 't1', nCaseid: 'c', total: 5 });
    await runs.failed('t1', 'Pagination stopped with an error.');
    expect(updates(db, 'run-1').at(-1)).toEqual(expect.objectContaining({ cStatus: 'failed', cMessage: 'Pagination stopped with an error.' }));
  });

  it('a database that is down never stops pagination', async () => {
    const runs = new PaginationRuns({ executeRef: async () => { throw new Error('down'); } }, opts());
    await expect(runs.begin({ nPtaskid: 't1', nCaseid: 'c', total: 1 })).resolves.toBeUndefined();
    await expect(runs.file('t1', 'C', { nID: 'f1' })).resolves.toBeUndefined();
    await expect(runs.stopped('t1')).resolves.toBeUndefined();
  });
});

describe('paginationFailWords', () => {
  it.each([
    ['no-tab', 'The file has no tab.'],
    ['download-failed', 'The file could not be downloaded.'],
    ['download-empty', 'The file is empty.'],
    ['stamp-failed', 'The page numbers could not be stamped.'],
    ['upload-failed', 'The paginated file could not be saved.'],
    ['no-fit', 'A reference does not fit on its pages, even wrapped and at the smallest size. Review the settings.'],
    ['exhibit-failed', 'Its exhibit number could not be read.'],
    [undefined, 'Pagination failed.'],
    ['other', 'Pagination failed.'],
  ])('%s -> %s', (code, words) => expect(paginationFailWords(code)).toBe(words));
});
