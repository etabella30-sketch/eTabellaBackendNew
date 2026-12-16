import { BadRequestException } from '@nestjs/common';
import { DocDeleteService } from './docdelete.service';

const CASE = '11111111-1111-1111-1111-111111111111';
const ME = 'c0000000-0000-0000-0000-00000000000a';
const SEC = '5e000000-0000-0000-0000-000000000001';
const DIR = 'b0000000-0000-0000-0000-000000000001';
const DOC = 'd0000000-0000-0000-0000-000000000001';
const DEL = 'de000000-0000-0000-0000-000000000001';

type Rows = Record<string, unknown>[];

/** Fake DbService: executeRef records calls and answers per procedure; the cache fake records invalidations. */
function fakeDb(answer?: Rows, fail = false) {
  const calls: { fn: string; params: Record<string, unknown> }[] = [];
  return {
    calls,
    async executeRef(fn: string, params: Record<string, unknown>) {
      calls.push({ fn, params: { ...params } });
      if (fail) return { success: false, error: 'db' };
      return { success: true, data: [answer ?? [{ msg: 1, value: 'OK' }]] };
    },
  };
}
function fakeCache() {
  const calls: unknown[][] = [];
  return { calls, async updateCache(...args: unknown[]) { calls.push(args); } };
}

const COUNTS = { nSections: 0, nFolders: 3, nFiles: 2, nMarks: 3, nLinks: 1, jNames: ['Pleadings'] };

describe('DocDeleteService', () => {
  describe('preview', () => {
    it('asks et_docdel in preview mode with the lists and the person from the token, and answers the counts', async () => {
      const db = fakeDb([{ msg: 1, value: 'OK', ...COUNTS }]);
      const res = await new DocDeleteService(db as never, fakeCache() as never)
        .preview({ nCaseid: CASE, jFolders: [DIR], nMasterid: ME });
      expect(db.calls).toEqual([{ fn: 'docdel', params: { cMode: 'preview', nCaseid: CASE, nMasterid: ME, jSections: [], jFolders: [DIR], jFiles: [] } }]);
      expect(res).toEqual({ msg: 1, value: COUNTS });
    });

    it('passes the database refusal on word for word', async () => {
      const db = fakeDb([{ msg: -1, value: '1 file(s) are in an OCR run. Cancel the run in Processes or wait for it to finish.' }]);
      expect(await new DocDeleteService(db as never, fakeCache() as never).preview({ nCaseid: CASE, jFiles: [DOC], nMasterid: ME }))
        .toEqual({ msg: -1, value: '1 file(s) are in an OCR run. Cancel the run in Processes or wait for it to finish.' });
    });

    it('a failed read says so, never a half answer', async () => {
      expect(await new DocDeleteService(fakeDb(undefined, true) as never, fakeCache() as never).preview({ nCaseid: CASE, jFiles: [DOC], nMasterid: ME }))
        .toEqual({ msg: -1, value: 'Could not count what would be deleted. Try again.' });
    });

    it('nothing picked, too many, or no signed-in person: refused before the database', async () => {
      const db = fakeDb();
      const svc = new DocDeleteService(db as never, fakeCache() as never);
      await expect(svc.preview({ nCaseid: CASE, nMasterid: ME })).rejects.toBeInstanceOf(BadRequestException);
      const many = Array.from({ length: 501 }, (_, i) => `d0000000-0000-0000-0000-${String(i).padStart(12, '0')}`);
      await expect(svc.preview({ nCaseid: CASE, jFiles: many, nMasterid: ME })).rejects.toBeInstanceOf(BadRequestException);
      await expect(svc.preview({ nCaseid: CASE, jFiles: [DOC] })).rejects.toBeInstanceOf(BadRequestException);
      expect(db.calls).toEqual([]);
    });
  });

  describe('apply', () => {
    it('sends the confirmed counts, answers the delete id, and clears the document caches', async () => {
      const db = fakeDb([{ msg: 1, value: 'Deleted', nDeleteid: DEL, nSections: 1, nFolders: 4, nFiles: 4 }]);
      const cache = fakeCache();
      const body = { nCaseid: CASE, jSections: [SEC], nSections: 1, nFolders: 4, nFiles: 4, nMasterid: ME };
      const res = await new DocDeleteService(db as never, cache as never).apply(body);
      expect(db.calls).toEqual([{ fn: 'docdel', params: { cMode: 'apply', nCaseid: CASE, nMasterid: ME, jSections: [SEC], jFolders: [], jFiles: [],
        nSections: 1, nFolders: 4, nFiles: 4 } }]);
      expect(res).toEqual({ msg: 1, value: 'Deleted', nDeleteid: DEL, nSections: 1, nFolders: 4, nFiles: 4 });
      expect(cache.calls).toEqual([[{ nCaseid: CASE }, ['bundledetail']]]);
    });

    it('what would go has changed: msg 2 with the new counts, nothing cleared', async () => {
      const db = fakeDb([{ msg: 2, value: 'What would be deleted has changed since you looked. Check the new counts and confirm again.', ...COUNTS, nFiles: 3 }]);
      const cache = fakeCache();
      const res = await new DocDeleteService(db as never, cache as never)
        .apply({ nCaseid: CASE, jFolders: [DIR], nSections: 0, nFolders: 3, nFiles: 2, nMasterid: ME });
      expect(res).toEqual({ msg: 2, value: 'What would be deleted has changed since you looked. Check the new counts and confirm again.',
        counts: { ...COUNTS, nFiles: 3 } });
      expect(cache.calls).toEqual([]);
    });

    it('a refusal or a failed call changes nothing and clears nothing', async () => {
      const cache = fakeCache();
      const refused = await new DocDeleteService(fakeDb([{ msg: -1, value: 'The Master Bundle section cannot be deleted.' }]) as never, cache as never)
        .apply({ nCaseid: CASE, jSections: [SEC], nSections: 1, nFolders: 0, nFiles: 0, nMasterid: ME });
      expect(refused).toEqual({ msg: -1, value: 'The Master Bundle section cannot be deleted.' });
      const failed = await new DocDeleteService(fakeDb(undefined, true) as never, cache as never)
        .apply({ nCaseid: CASE, jSections: [SEC], nSections: 1, nFolders: 0, nFiles: 0, nMasterid: ME });
      expect(failed).toEqual({ msg: -1, value: 'Nothing was deleted. Try again.' });
      expect(cache.calls).toEqual([]);
    });

    it('a cache that fails to clear does not turn a done delete into an error', async () => {
      const db = fakeDb([{ msg: 1, value: 'Deleted', nDeleteid: DEL, nSections: 0, nFolders: 0, nFiles: 1 }]);
      const cache = { async updateCache() { throw new Error('redis'); } };
      const res = await new DocDeleteService(db as never, cache as never)
        .apply({ nCaseid: CASE, jFiles: [DOC], nSections: 0, nFolders: 0, nFiles: 1, nMasterid: ME });
      expect(res).toMatchObject({ msg: 1, nDeleteid: DEL });
    });

    it('apply without the confirmed counts is refused before the database', async () => {
      const db = fakeDb();
      await expect(new DocDeleteService(db as never, fakeCache() as never)
        .apply({ nCaseid: CASE, jFiles: [DOC], nMasterid: ME } as never)).rejects.toBeInstanceOf(BadRequestException);
      expect(db.calls).toEqual([]);
    });
  });
});
