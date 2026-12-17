import { HttpException } from '@nestjs/common';
import {
  assertCanInsertRecent,
  filterRecentFiles,
  RECENT_DOCS_ACCESSIBLE_LIMIT_SQL,
  RECENT_DOCS_ACCESSIBLE_SQL,
  RECENT_INSERT_TARGET_LIMIT_SQL,
  RECENT_INSERT_TARGET_SQL,
} from './recent-files-gate';

/*
 * Task 31 fix round 2 (re-review out of scope 2): recent files leaked document names.
 *  - bundles-creations/insert/recent: nBDid must be a document of the named case, and the caller an active member of it
 *    (switch on: not ended) or already the owner of a RecentFiles row for it; a platform admin needs only the first.
 *  - bundles/recentFile: a non-admin gets only documents of cases where they hold an active row (switch on: not ended),
 *    whatever cType (P / N list across cases); so a session assignee with no team row gets no document names.
 * The database is a stand-in answering the texts from the world below.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const CASE = 'c1111111-1111-4111-8111-111111111111';
const OTHER_CASE = 'c2222222-2222-4222-8222-222222222222';
const ENDED_CASE = 'c3333333-3333-4333-8333-333333333333';
const DOC = 'd1111111-1111-4111-8111-111111111111'; // in CASE
const DOC_OTHER = 'd2222222-2222-4222-8222-222222222222'; // in OTHER_CASE
const DOC_ENDED = 'd3333333-3333-4333-8333-333333333333'; // in ENDED_CASE
const DOC_OWN_ROW = 'd4444444-4444-4444-8444-444444444444'; // in OTHER_CASE; ME already has a RecentFiles row for it

const DOC_CASE: Record<string, string> = { [DOC]: CASE, [DOC_OTHER]: OTHER_CASE, [DOC_ENDED]: ENDED_CASE, [DOC_OWN_ROW]: OTHER_CASE };
const world = { member: new Set([CASE, ENDED_CASE]), ended: new Set([ENDED_CASE]), ownRows: new Set([DOC_OWN_ROW]) };

function db(fail = false) {
  return {
    rowQuery: jest.fn(async (text: string, p: any[]) => {
      if (fail) return { success: false, error: 'x' };
      const limit = text === RECENT_INSERT_TARGET_LIMIT_SQL || text === RECENT_DOCS_ACCESSIBLE_LIMIT_SQL;
      const open = (c: string) => world.member.has(c) && !(limit && world.ended.has(c));
      if (text === RECENT_INSERT_TARGET_SQL || text === RECENT_INSERT_TARGET_LIMIT_SQL) {
        const [nBDid, nCaseid, user] = p;
        return { success: true, data: [{ bDocInCase: DOC_CASE[nBDid] === nCaseid, bMember: user === ME && open(nCaseid), bOwnRow: user === ME && world.ownRows.has(nBDid) }] };
      }
      if (text === RECENT_DOCS_ACCESSIBLE_SQL || text === RECENT_DOCS_ACCESSIBLE_LIMIT_SQL) {
        const [ids, user] = p;
        return { success: true, data: (ids as string[]).filter((d) => user === ME && open(DOC_CASE[d])).map((nBundledetailid) => ({ nBundledetailid })) };
      }
      throw new Error('unexpected query');
    }),
  };
}
const status = (p: Promise<unknown>) => p.then(() => 200, (e) => (e instanceof HttpException ? e.getStatus() : 'other'));

describe('insert/recent: the document is in the case and the caller may record it (out of scope 2)', () => {
  it.each([true, false])('switch %p: a member, a document of their case: served', async (on) => {
    expect(await status(assertCanInsertRecent(db(), { nBDid: DOC, nCaseid: CASE, nMasterid: ME }, false, () => on))).toBe(200);
  });

  it('a document of ANOTHER case named under my case: 403 (the SP is never reached)', async () => {
    expect(await status(assertCanInsertRecent(db(), { nBDid: DOC_OTHER, nCaseid: CASE, nMasterid: ME }, false, () => true))).toBe(403);
  });

  it('a document of a case I am not on: 403; unless I already own a recent row for it', async () => {
    expect(await status(assertCanInsertRecent(db(), { nBDid: DOC_OTHER, nCaseid: OTHER_CASE, nMasterid: ME }, false, () => true))).toBe(403);
    expect(await status(assertCanInsertRecent(db(), { nBDid: DOC_OWN_ROW, nCaseid: OTHER_CASE, nMasterid: ME }, false, () => true))).toBe(200);
  });

  it('an ended case: refused with the switch on, served with it off', async () => {
    expect(await status(assertCanInsertRecent(db(), { nBDid: DOC_ENDED, nCaseid: ENDED_CASE, nMasterid: ME }, false, () => true))).toBe(403);
    expect(await status(assertCanInsertRecent(db(), { nBDid: DOC_ENDED, nCaseid: ENDED_CASE, nMasterid: ME }, false, () => false))).toBe(200);
  });

  it('a platform admin: only the document-in-case test', async () => {
    expect(await status(assertCanInsertRecent(db(), { nBDid: DOC_OTHER, nCaseid: OTHER_CASE, nMasterid: ME }, true, () => true))).toBe(200);
    expect(await status(assertCanInsertRecent(db(), { nBDid: DOC_OTHER, nCaseid: CASE, nMasterid: ME }, true, () => true))).toBe(403);
  });

  it('malformed or missing ids: 403 with no query; a failed look-up: 503', async () => {
    const d = db();
    expect(await status(assertCanInsertRecent(d, { nBDid: 'x', nCaseid: CASE, nMasterid: ME }, false, () => true))).toBe(403);
    expect(await status(assertCanInsertRecent(d, { nBDid: DOC, nCaseid: CASE }, false, () => true))).toBe(403);
    expect(d.rowQuery).not.toHaveBeenCalled();
    expect(await status(assertCanInsertRecent(db(true), { nBDid: DOC, nCaseid: CASE, nMasterid: ME }, false, () => true))).toBe(503);
  });
});

describe('recentFile: only documents of cases the caller is on (out of scope 2)', () => {
  const ROWS = [DOC, DOC_OTHER, DOC_ENDED].map((nBundledetailid) => ({ nBundledetailid, cName: `name-${nBundledetailid.slice(0, 2)}` }));

  it('switch on: P / N lists drop documents of other and ended cases', async () => {
    const d = db();
    expect(await filterRecentFiles(d, ROWS, ME, false, () => true)).toEqual([ROWS[0]]);
    expect(d.rowQuery).toHaveBeenCalledWith(RECENT_DOCS_ACCESSIBLE_LIMIT_SQL, [[DOC, DOC_OTHER, DOC_ENDED], ME]);
  });

  it('switch off: other cases dropped, the ended case kept', async () => {
    expect(await filterRecentFiles(db(), ROWS, ME, false, () => false)).toEqual([ROWS[0], ROWS[2]]);
  });

  it('a session assignee with no team row gets no document names', async () => {
    const ASSIGNEE = '99999999-9999-4999-8999-999999999999';
    expect(await filterRecentFiles(db(), ROWS, ASSIGNEE, false, () => true)).toEqual([]);
  });

  it('a platform admin: unchanged, no query; an empty list: no query', async () => {
    const d = db();
    expect(await filterRecentFiles(d, ROWS, ME, true, () => true)).toEqual(ROWS);
    expect(await filterRecentFiles(d, [], ME, false, () => true)).toEqual([]);
    expect(d.rowQuery).not.toHaveBeenCalled();
  });

  it('no caller or a failed look-up: nothing (fail closed); a non-list answer passes through', async () => {
    expect(await filterRecentFiles(db(), ROWS, undefined, false, () => true)).toEqual([]);
    expect(await filterRecentFiles(db(true), ROWS, ME, false, () => true)).toEqual([]);
    const err = { msg: -1 };
    expect(await filterRecentFiles(db(), err as any, ME, false, () => true)).toBe(err);
  });
});

describe('the document case resolver (Task 31 fix round 3, M5)', () => {
  it('every text finds the case through the section or the bundle section (COALESCE), as DOCUMENT_SESSION_ASSIGNED_SQL does', () => {
    for (const text of [RECENT_INSERT_TARGET_SQL, RECENT_INSERT_TARGET_LIMIT_SQL, RECENT_DOCS_ACCESSIBLE_SQL, RECENT_DOCS_ACCESSIBLE_LIMIT_SQL]) {
      const t = text.replace(/\s+/g, ' ');
      expect(t).toContain('LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"');
      expect(t).toContain('s."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")');
      expect(t).not.toMatch(/s\."nSectionid" = bd\."nSectionid"/);
    }
  });
});
