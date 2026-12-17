import { AutolinkRunner, AutolinkJob, ambiguousRefs, autolinkFailWords } from './autolink-runner';
import { AutolinkWorker } from './autolink-worker';

type Call = { fn: string; params: Record<string, any> };

const FILES = [
  { id: 'f1', key: 'doc/c/f1.pdf', tab: 'A1', name: 'Claim.pdf' },
  { id: 'f2', key: 'doc/c/f2.pdf', tab: 'A2', name: 'Reply.pdf' },
  { id: 'f3', key: 'doc/c/f3.pdf', tab: null, name: 'Scan.pdf' },
];
const REFS = [{ id: 'f1', tab: 'A1', exhibit: null }, { id: 'f2', tab: 'A2', exhibit: 'C-2' }];
const LINK = { page: 1, x0: 1, y0: 2, x1: 3, y1: 4, target: 'f2', kind: 'T', text: 'A2', toPage: null, toPage2: null, toLine: null, toLine2: null };

function fakeDb(opts: { scope?: any; saveFails?: string[]; cancelAfter?: number } = {}) {
  const calls: Call[] = [];
  let updates = 0;
  return {
    calls,
    async executeRef(fn: string, params: Record<string, any>) {
      calls.push({ fn, params: JSON.parse(JSON.stringify(params)) });
      if (fn === 'autolink_scope') {
        return { success: true, data: [[opts.scope ?? { msg: 1, cScope: 'DA1 Claimant and its folders', jFiles: FILES, jRefs: REFS }]] };
      }
      if (fn === 'autolink_save') {
        if (opts.saveFails?.includes(params['nBundledetailid'])) return { success: false, error: 'x' };
        return { success: true, data: [[{ msg: 1, nAdded: params['jLinks'].length, nRemoved: 0, nDropped: 0 }]] };
      }
      if (fn === 'process_update') {
        updates++;
        return { success: true, data: [[{ msg: 1, bCancel: opts.cancelAfter !== undefined && updates > opts.cancelAfter }]] };
      }
      return { success: true, data: [[{ msg: 1 }]] };
    },
  };
}

/** A worker stand-in: answers refs, then each file by the table given (default: one link). */
function fakeWorkers(answers: Record<string, any> = {}, opts: { refsFail?: boolean } = {}) {
  const made: { sent: any[]; closed: boolean }[] = [];
  const newWorker = (): AutolinkWorker => {
    const me = { sent: [] as any[], closed: false };
    made.push(me);
    let alive = true;
    return {
      get alive() { return alive; },
      async request(msg: any) {
        me.sent.push(msg);
        if (msg.op === 'refs') {
          if (opts.refsFail) { alive = false; throw new Error('worker stopped'); }
          // the case's shared references: Z9 is never found in these files, so the report must not name it
          return { op: 'refs', ok: true, nRefs: 3, ambiguous: [{ ref: 'B1', ids: ['x', 'y'] }, { ref: 'Z9', ids: ['p', 'q'] }] };
        }
        const a = answers[msg.id];
        if (a instanceof Error) { alive = false; throw a; }
        return a ?? { op: 'file', ok: true, id: msg.id, pages: 2, noText: false, links: [LINK], counts: { links: 1 },
                      shared: msg.id === 'f2' ? ['B1', ' C-2 '] : msg.id === 'f1' ? ['B1'] : [] };
      },
      async close() { me.closed = true; alive = false; },
    };
  };
  return { made, newWorker };
}

const JOB: AutolinkJob = { nProcessid: 'run-1', lockOwner: 'owner-1', nCaseid: 'c', nSectionid: 's', nBundleid: 'b', nMasterid: 'u' };

function runner(db: any, workers: ReturnType<typeof fakeWorkers>, lanes = 2) {
  const lock = { renew: jest.fn(async () => undefined), release: jest.fn(async () => undefined) };
  const notify = jest.fn(async () => undefined);
  const r = new AutolinkRunner({ db, newWorker: workers.newWorker, lock, notify, lanes, tracker: { minIntervalMs: 0, log: () => undefined } });
  return { r, lock, notify };
}

const updates = (db: ReturnType<typeof fakeDb>) => db.calls.filter(c => c.fn === 'process_update').map(c => c.params);

describe('ambiguousRefs', () => {
  it('lists the references two or more documents share, at most 200, as the report shows them', () => {
    expect(ambiguousRefs([{ ref: 'B1', ids: ['x', 'y'] }, { ref: ' C-2 ', ids: ['p', 'q', 'r'] }, { ids: ['z'] }, null, 'D4']))
      .toEqual(['B1', 'C-2', 'D4']);
    expect(ambiguousRefs(Array.from({ length: 250 }, (_, i) => ({ ref: `A${i}` })))).toHaveLength(200);
    expect(ambiguousRefs(undefined)).toEqual([]);
  });
});

describe('AutolinkRunner', () => {
  it('reads the scope, links every file, saves each file once, and finishes done', async () => {
    const db = fakeDb();
    const w = fakeWorkers();
    const { r, lock, notify } = runner(db, w);
    await expect(r.run(JOB)).resolves.toBe('done');
    expect(db.calls[0]).toEqual({ fn: 'autolink_scope', params: { nCaseid: 'c', nSectionid: 's', nBundleid: 'b', nBundledetailid: null } });
    const saves = db.calls.filter(c => c.fn === 'autolink_save').map(c => c.params);
    expect(saves.map(s => s['nBundledetailid']).sort()).toEqual(['f1', 'f2', 'f3']);
    expect(saves[0]).toEqual({ nCaseid: 'c', nBundledetailid: expect.any(String), nMasterid: 'u', cKinds: 'TE', jLinks: [LINK] });
    expect(updates(db)[0]).toEqual(expect.objectContaining({ nProcessid: 'run-1', cStatus: 'running', nTotal: 3 }));
    expect(updates(db).at(-1)).toEqual(expect.objectContaining({ cStatus: 'done', nDone: 3, nFailed: 0,
      jSummary: expect.objectContaining({ nLinks: 3, nAmbiguous: 2 }) }));
    // the report names the shared references FOUND in the files, each once, not every shared one of the case
    expect([...updates(db).at(-1)!['jSummary']['aAmbiguous']].sort()).toEqual(['B1', 'C-2']);
    expect(w.made).toHaveLength(2);
    expect(w.made.every(m => m.sent[0].op === 'refs' && m.sent[0].refs === REFS && m.sent[0].kinds === 'TE' && m.closed)).toBe(true);
    expect(w.made.flatMap(m => m.sent).filter(s => s.op === 'file').map(s => [s.id, s.key]).sort())
      .toEqual(FILES.map(f => [f.id, f.key]).sort());
    expect(lock.release).toHaveBeenCalledWith('s', 'owner-1');
    expect(lock.renew).toHaveBeenCalledWith('s', 'owner-1');
    expect(notify).toHaveBeenCalledWith({ nCaseid: 'c', nMasterid: 'u', ok: true, message: '3 links in 3 files.' });
  });

  it('a run of one kind tells the finder and every save which kind (v2.1: the other kind is kept)', async () => {
    const db = fakeDb();
    const w = fakeWorkers();
    const { r } = runner(db, w);
    await expect(r.run({ ...JOB, cKinds: 'E' })).resolves.toBe('done');
    expect(w.made.every(m => m.sent[0].op === 'refs' && m.sent[0].kinds === 'E')).toBe(true);
    const saves = db.calls.filter(c => c.fn === 'autolink_save').map(c => c.params);
    expect(saves).toHaveLength(3);
    expect(saves.every(s => s['cKinds'] === 'E')).toBe(true);
  });

  it('a file the finder cannot read keeps its links (no save) and is listed with the reason', async () => {
    const db = fakeDb();
    const w = fakeWorkers({ f2: { op: 'file', ok: false, id: 'f2', error: 'download failed: NoSuchKey' } });
    const { r, notify } = runner(db, w, 1);
    await expect(r.run(JOB)).resolves.toBe('partial');
    expect(db.calls.filter(c => c.fn === 'autolink_save').map(c => c.params['nBundledetailid'])).toEqual(['f1', 'f3']);
    expect(db.calls.find(c => c.fn === 'process_item')!.params).toEqual({ nProcessid: 'run-1', nBundledetailid: 'f2', cName: 'Tab A2',
      cResult: 'failed', cReason: 'The file could not be downloaded.' });
    expect(notify).toHaveBeenCalledWith(expect.objectContaining({ ok: true, message: '2 links in 2 files. 1 file failed.' }));
  });

  it('a file with no text is skipped (kept as it is), with a hint to run OCR', async () => {
    const db = fakeDb();
    const w = fakeWorkers({ f3: { op: 'file', ok: true, id: 'f3', pages: 4, noText: true, links: [], counts: {} } });
    const { r } = runner(db, w, 1);
    await expect(r.run(JOB)).resolves.toBe('done');
    expect(db.calls.filter(c => c.fn === 'autolink_save').map(c => c.params['nBundledetailid'])).toEqual(['f1', 'f2']);
    expect(db.calls.find(c => c.fn === 'process_item')!.params).toEqual(expect.objectContaining({ nBundledetailid: 'f3', cName: 'Scan.pdf',
      cResult: 'skipped', cReason: 'No text in this file. Run OCR on it first.' }));
    expect(updates(db).at(-1)).toEqual(expect.objectContaining({ cStatus: 'done', nDone: 2, nSkipped: 1 }));
  });

  it('a save the database refuses fails that file only', async () => {
    const db = fakeDb({ saveFails: ['f1'] });
    const { r } = runner(db, fakeWorkers(), 1);
    await expect(r.run(JOB)).resolves.toBe('partial');
    expect(db.calls.find(c => c.fn === 'process_item')!.params).toEqual(expect.objectContaining({ nBundledetailid: 'f1',
      cReason: 'The links could not be saved.' }));
  });

  it('a worker that stops is replaced for the next file', async () => {
    const db = fakeDb();
    const w = fakeWorkers({ f1: new Error('timeout') });
    const { r } = runner(db, w, 1);
    await expect(r.run(JOB)).resolves.toBe('partial');
    expect(w.made).toHaveLength(2);
    expect(db.calls.find(c => c.fn === 'process_item')!.params['cReason']).toBe('The file took too long to read.');
    expect(db.calls.filter(c => c.fn === 'autolink_save').map(c => c.params['nBundledetailid'])).toEqual(['f2', 'f3']);
  });

  it('Cancel in Admin > Processes stops after the file in hand', async () => {
    const db = fakeDb({ cancelAfter: 1 }); // the 'running' write, then the first progress answers cancel
    const { r, lock, notify } = runner(db, fakeWorkers(), 1);
    await expect(r.run(JOB)).resolves.toBe('cancelled');
    expect(db.calls.filter(c => c.fn === 'autolink_save')).toHaveLength(1);
    expect(updates(db).at(-1)).toEqual(expect.objectContaining({ cStatus: 'cancelled', nDone: 1 }));
    expect(lock.release).toHaveBeenCalled();
    expect(notify).toHaveBeenCalledWith(expect.objectContaining({ ok: false, message: 'Stopped. 1 link in 1 file.' }));
  });

  it('a scope that is refused ends the run failed with the reason, and nothing is linked', async () => {
    const db = fakeDb({ scope: { msg: -1, value: 'The folder is not in this section.' } });
    const w = fakeWorkers();
    const { r, lock, notify } = runner(db, w);
    await expect(r.run(JOB)).resolves.toBe('failed');
    expect(w.made).toHaveLength(0);
    expect(updates(db).at(-1)).toEqual(expect.objectContaining({ cStatus: 'failed', cMessage: 'The folder is not in this section.' }));
    expect(lock.release).toHaveBeenCalledWith('s', 'owner-1');
    expect(notify).toHaveBeenCalledWith(expect.objectContaining({ ok: false, message: 'The folder is not in this section.' }));
  });

  it('a finder that cannot start ends the run failed and links nothing', async () => {
    const db = fakeDb();
    const { r } = runner(db, fakeWorkers({}, { refsFail: true }));
    await expect(r.run(JOB)).resolves.toBe('failed');
    expect(db.calls.filter(c => c.fn === 'autolink_save')).toHaveLength(0);
    expect(updates(db).at(-1)).toEqual(expect.objectContaining({ cStatus: 'failed', cMessage: 'The link finder could not start.' }));
  });

  it('no PDF in the scope ends done with nothing to do', async () => {
    const db = fakeDb({ scope: { msg: 1, cScope: 'x', jFiles: [], jRefs: REFS } });
    const w = fakeWorkers();
    const { r } = runner(db, w);
    await expect(r.run(JOB)).resolves.toBe('done');
    expect(w.made).toHaveLength(0);
    expect(updates(db).at(-1)).toEqual(expect.objectContaining({ cStatus: 'done', cMessage: 'There was no PDF to link.' }));
  });

  it('a database that is down ends the run failed without throwing, and frees the section', async () => {
    const db = { executeRef: async () => { throw new Error('down'); } };
    const { r, lock } = runner(db, fakeWorkers());
    await expect(r.run(JOB)).resolves.toBe('failed');
    expect(lock.release).toHaveBeenCalled();
  });
});

describe('autolinkFailWords', () => {
  it.each([
    ['timeout', 'The file took too long to read.'],
    ['worker stopped', 'The link finder stopped on this file.'],
    ['download failed: NoSuchKey', 'The file could not be downloaded.'],
    ['missing storage credentials', 'File storage is not set up for the link finder.'],
    ['missing storage bucket', 'File storage is not set up for the link finder.'],
    ['cannot read PDF: ValueError', 'The file could not be read as a PDF.'],
    ['file not found', 'The file could not be found.'],
    [undefined, 'The file could not be linked.'],
  ])('%s -> %s', (code, words) => expect(autolinkFailWords(code as any)).toBe(words));
});
