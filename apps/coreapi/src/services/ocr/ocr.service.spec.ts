import { BadRequestException, ForbiddenException } from '@nestjs/common';
import { OcrService } from './ocr.service';

const CASE = '11111111-1111-1111-1111-111111111111';
const ME = 'c0000000-0000-0000-0000-00000000000a';
const RUN = 'f0000000-0000-0000-0000-000000000001';
const JOB = 'f0000000-0000-0000-0000-0000000000aa';
const SEC = '5e000000-0000-0000-0000-000000000001';

type Rows = Record<string, unknown>[];

/** Fake DbService: rowQuery answers the Case Admin check; executeRef records calls and answers per procedure. */
function fakeDb(opts: { caseAdmin?: boolean; answers?: Record<string, Rows>; fail?: string[] } = {}) {
  const calls: { fn: string; params: Record<string, unknown> }[] = [];
  return {
    calls,
    async rowQuery() {
      return { success: true, data: opts.caseAdmin ? [{ '?column?': 1 }] : [] };
    },
    async executeRef(fn: string, params: Record<string, unknown>) {
      calls.push({ fn, params: { ...params } });
      if (opts.fail?.includes(fn)) return { success: false, error: 'db' };
      return { success: true, data: [opts.answers?.[fn] ?? [{ msg: 1, value: 'OK' }]] };
    },
  };
}

describe('OcrService', () => {
  describe('scope', () => {
    it('asks the database which files a folder would read, ids from the request and the person from the token', async () => {
      const db = fakeDb({ answers: { ocr3_scope: [{ msg: 1, value: 'OK', cScope: 'A and its folders', nFiles: 2, nPages: 15, nNoPages: 0, nBusy: 1 }] } });
      const res = await new OcrService(db as never).scope({ nCaseid: CASE, nSectionid: SEC, nBundleid: RUN, nMasterid: ME });
      expect(db.calls).toEqual([{ fn: 'ocr3_scope', params: { nCaseid: CASE, nSectionid: SEC, nBundleid: RUN, nBundledetailid: null, jFiles: null } }]);
      expect(res).toEqual({ msg: 1, value: { cScope: 'A and its folders', nFiles: 2, nPages: 15, nNoPages: 0, nBusy: 1 } });
    });

    it('sends picked files as a list', async () => {
      const db = fakeDb();
      await new OcrService(db as never).scope({ nCaseid: CASE, jFiles: [JOB, RUN], nMasterid: ME });
      expect(db.calls[0].params['jFiles']).toEqual([JOB, RUN]);
    });

    it('passes on the database refusal word for word', async () => {
      const db = fakeDb({ answers: { ocr3_scope: [{ msg: -1, value: 'The folder is not in this section.' }] } });
      expect(await new OcrService(db as never).scope({ nCaseid: CASE, nSectionid: SEC, nBundleid: RUN }))
        .toEqual({ msg: -1, value: 'The folder is not in this section.' });
    });

    it('a failed read says so, never a half answer', async () => {
      const db = fakeDb({ fail: ['ocr3_scope'] });
      expect(await new OcrService(db as never).scope({ nCaseid: CASE, nSectionid: SEC })).toEqual({ msg: -1, value: 'Could not count the files. Try again.' });
    });
  });

  describe('start', () => {
    it('starts a run as the signed-in person, Accurate engine and English unless asked otherwise', async () => {
      const db = fakeDb({ answers: { ocr3_start: [{ msg: 1, value: 'OCR started.', nProcessid: RUN, nTotal: 2, nBusy: 0, cScope: 'A and its folders' }] } });
      const res = await new OcrService(db as never).start({ nCaseid: CASE, nSectionid: SEC, nBundleid: RUN, nMasterid: ME });
      expect(db.calls[0]).toEqual({ fn: 'ocr3_start', params: { nCaseid: CASE, nSectionid: SEC, nBundleid: RUN, nBundledetailid: null,
        jFiles: null, cPages: null, cEngine: 'ppocr', cLanguages: 'eng', nMasterid: ME, cTrigger: 'manual' } });
      expect(res).toEqual({ msg: 1, value: 'OCR started.', nProcessid: RUN, nTotal: 2, nBusy: 0, cScope: 'A and its folders' });
    });

    it('keeps the chosen engine and page range', async () => {
      const db = fakeDb();
      await new OcrService(db as never).start({ nCaseid: CASE, nSectionid: SEC, nBundledetailid: JOB, cPages: ' 3-7, 12 ', cEngine: 'tesseract', nMasterid: ME });
      expect(db.calls[0].params).toMatchObject({ cPages: '3-7, 12', cEngine: 'tesseract', nBundledetailid: JOB });
    });

    it('never starts without a person', async () => {
      const db = fakeDb();
      await expect(new OcrService(db as never).start({ nCaseid: CASE, nSectionid: SEC })).rejects.toBeInstanceOf(BadRequestException);
      expect(db.calls).toEqual([]);
    });

    it('passes on the database refusal', async () => {
      const db = fakeDb({ answers: { ocr3_start: [{ msg: -1, value: 'There is no PDF to read here.' }] } });
      expect(await new OcrService(db as never).start({ nCaseid: CASE, nSectionid: SEC, nMasterid: ME })).toEqual({ msg: -1, value: 'There is no PDF to read here.' });
    });

    it('a failed write says so', async () => {
      const db = fakeDb({ fail: ['ocr3_start'] });
      expect(await new OcrService(db as never).start({ nCaseid: CASE, nSectionid: SEC, nMasterid: ME })).toEqual({ msg: -1, value: 'OCR could not start. Try again.' });
    });
  });

  describe('control', () => {
    it('checks the run is in the case first (case view), then pauses it as the signed-in person', async () => {
      const db = fakeDb({ answers: { ocr3_run: [{ msg: 1, nProcessid: RUN }], ocr3_control: [{ msg: 1, value: 'Paused.' }] } });
      const res = await new OcrService(db as never).control({ nCaseid: CASE, nProcessid: RUN, cAction: 'pause', nMasterid: ME }, false);
      expect(db.calls).toEqual([
        { fn: 'ocr3_run', params: { cView: 'case', nCaseid: CASE, nMasterid: ME, nProcessid: RUN } },
        { fn: 'ocr3_control', params: { nProcessid: RUN, cAction: 'pause', nMasterid: ME } },
      ]);
      expect(res).toEqual({ msg: 1, value: 'Paused.' });
    });

    it('a run of another case is not found and is not touched', async () => {
      const db = fakeDb({ answers: { ocr3_run: [{ msg: -1, value: 'Process not found.' }] } });
      expect(await new OcrService(db as never).control({ nCaseid: CASE, nProcessid: RUN, cAction: 'cancel', nMasterid: ME }, false))
        .toEqual({ msg: -1, value: 'Process not found.' });
      expect(db.calls.map((c) => c.fn)).toEqual(['ocr3_run']);
    });

    it('a super admin controls any run (all view, no case needed)', async () => {
      const db = fakeDb({ answers: { ocr3_run: [{ msg: 1 }] } });
      await new OcrService(db as never).control({ nProcessid: RUN, cAction: 'retry_failed', nMasterid: ME }, true);
      expect(db.calls[0].params).toEqual({ cView: 'all', nCaseid: null, nMasterid: ME, nProcessid: RUN });
      expect(db.calls[1].params).toEqual({ nProcessid: RUN, cAction: 'retry_failed', nMasterid: ME });
    });

    it('refuses an action that is not one of the four (pause all is its own route)', async () => {
      const db = fakeDb();
      await expect(new OcrService(db as never).control({ nCaseid: CASE, nProcessid: RUN, cAction: 'pause_all' as never, nMasterid: ME }, true))
        .rejects.toBeInstanceOf(BadRequestException);
      expect(db.calls).toEqual([]);
    });

    it('anyone but a super admin must name the case', async () => {
      const db = fakeDb();
      await expect(new OcrService(db as never).control({ nProcessid: RUN, cAction: 'pause', nMasterid: ME }, false)).rejects.toBeInstanceOf(BadRequestException);
    });
  });

  describe('pause all', () => {
    it('only a super admin may pause or resume all OCR', async () => {
      const db = fakeDb();
      await expect(new OcrService(db as never).pauseAll({ bPause: true, nMasterid: ME }, false)).rejects.toBeInstanceOf(ForbiddenException);
      expect(db.calls).toEqual([]);
    });

    it('pause and resume all as the signed-in super admin', async () => {
      const db = fakeDb();
      await new OcrService(db as never).pauseAll({ bPause: true, nMasterid: ME }, true);
      await new OcrService(db as never).pauseAll({ bPause: false, nMasterid: ME }, true);
      expect(db.calls.map((c) => c.params)).toEqual([{ cAction: 'pause_all', nMasterid: ME }, { cAction: 'resume_all', nMasterid: ME }]);
    });
  });

  describe('reads (the progress page)', () => {
    it('views follow Admin > Processes: super admin all, Case Admin the case, anyone else their own runs', async () => {
      const admin = fakeDb();
      await new OcrService(admin as never).run({ nProcessid: RUN, nMasterid: ME }, true);
      expect(admin.calls[0].params).toEqual({ cView: 'all', nCaseid: null, nMasterid: ME, nProcessid: RUN });
      const caseAdmin = fakeDb({ caseAdmin: true });
      await new OcrService(caseAdmin as never).run({ nCaseid: CASE, nProcessid: RUN, nMasterid: ME }, false);
      expect(caseAdmin.calls[0].params['cView']).toBe('case');
      const member = fakeDb({ caseAdmin: false });
      await new OcrService(member as never).run({ nCaseid: CASE, nProcessid: RUN, nMasterid: ME }, false);
      expect(member.calls[0].params['cView']).toBe('own');
    });

    it('anyone but a super admin must name the case to read', async () => {
      await expect(new OcrService(fakeDb() as never).run({ nProcessid: RUN, nMasterid: ME }, false)).rejects.toBeInstanceOf(BadRequestException);
    });

    it('run: one row, or the refusal', async () => {
      const db = fakeDb({ answers: { ocr3_run: [{ msg: 1, nProcessid: RUN, cStatus: 'running' }] } });
      expect(await new OcrService(db as never).run({ nProcessid: RUN, nMasterid: ME }, true)).toEqual({ msg: 1, value: { msg: 1, nProcessid: RUN, cStatus: 'running' } });
      const gone = fakeDb({ answers: { ocr3_run: [{ msg: -1, value: 'Process not found.' }] } });
      expect(await new OcrService(gone as never).run({ nProcessid: RUN, nMasterid: ME }, true)).toEqual({ msg: -1, value: 'Process not found.' });
    });

    it('files: filtered and paged, with the total', async () => {
      const db = fakeDb({ answers: { ocr3_files: [{ msg: 1, nJobid: JOB, nResultTotal: 7 }] } });
      const res = await new OcrService(db as never).files({ nProcessid: RUN, cFilter: 'failed', nPage: 2, nPageSize: 20, nMasterid: ME }, true);
      expect(db.calls[0].params).toEqual({ cView: 'all', nCaseid: null, nMasterid: ME, nProcessid: RUN, cFilter: 'failed', nPage: 2, nPageSize: 20 });
      expect(res).toEqual({ msg: 1, value: [{ msg: 1, nJobid: JOB, nResultTotal: 7 }], nTotal: 7 });
    });

    it('files: none is an empty list, not an error', async () => {
      const db = fakeDb({ answers: { ocr3_files: [] } });
      expect(await new OcrService(db as never).files({ nProcessid: RUN, nMasterid: ME }, true)).toEqual({ msg: 1, value: [], nTotal: 0 });
      expect(db.calls[0].params).toMatchObject({ cFilter: 'all', nPage: 1, nPageSize: 50 });
    });

    it('pages and the live log go through the same view', async () => {
      const db = fakeDb({ caseAdmin: true, answers: { ocr3_pages: [{ msg: 1, nPage: 1 }], ocr3_events: [{ msg: 1, nEventid: '9' }] } });
      const svc = new OcrService(db as never);
      expect(await svc.pages({ nCaseid: CASE, nJobid: JOB, nMasterid: ME }, false)).toEqual({ msg: 1, value: [{ msg: 1, nPage: 1 }] });
      expect(await svc.events({ nCaseid: CASE, nProcessid: RUN, nAfter: 8, nMasterid: ME }, false)).toEqual({ msg: 1, value: [{ msg: 1, nEventid: '9' }] });
      expect(db.calls.map((c) => c.params)).toEqual([
        { cView: 'case', nCaseid: CASE, nMasterid: ME, nJobid: JOB },
        { cView: 'case', nCaseid: CASE, nMasterid: ME, nProcessid: RUN, nAfter: 8, nLimit: 100 },
      ]);
    });

    it('a refused read is passed on; a failed read says so', async () => {
      const refused = fakeDb({ answers: { ocr3_events: [{ msg: -1, value: 'Process not found.' }] } });
      expect(await new OcrService(refused as never).events({ nProcessid: RUN, nMasterid: ME }, true)).toEqual({ msg: -1, value: 'Process not found.' });
      const down = fakeDb({ fail: ['ocr3_pages'] });
      expect(await new OcrService(down as never).pages({ nJobid: JOB, nMasterid: ME }, true)).toEqual({ msg: -1, value: 'Could not read the OCR progress. Try again.' });
    });
  });
});
