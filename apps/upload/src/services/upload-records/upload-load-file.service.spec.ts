/**
 * Load file: details written by the server (upload redesign 2026-12-17, PLAN 7.6; migration 17c), behind
 * UPLOAD_RECORDS_ENABLED. Owner 2026-12-17: only a Case Admin of the case or a Super Admin may have details written by
 * the server.
 *  - register (POST upload/load-file): checked like the other upload routes, then Case Admin / Super Admin, then the
 *    batch's starter; every file named must be a file of THIS batch; rows stored with et_upload_loadfile_rows_add;
 *    once every row is in, matched (exact, confirmed suggestion, conflict) and confirmed; sending again is harmless;
 *  - apply (after a document of the batch is saved): the row of that upload file (+ path inside its ZIP) is found, its
 *    non-empty values written through et_admin_update_bundle_details (the Batch file path; blank never erases), and the
 *    result recorded with et_upload_loadfile_applied; nothing ever thrown;
 *  - results (GET upload/load-file/results): the rows with their results, for the starter, a Case Admin or a Super Admin.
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

import { BadRequestException, ConflictException, ForbiddenException, NotFoundException, ServiceUnavailableException } from '@nestjs/common';
import { assertUploadCaseAccess, assertUploadWithinLimit } from '../../auth/upload-access';
import { assertUploadAllowed } from '@app/global/utility/module-permission/module-permission';
import {
  LOAD_FILE_NOT_ADMIN, LOAD_FILE_NOT_STARTER, LOAD_FILE_STORAGE_VERSION, UploadLoadFileService, normalizeEntryPath,
} from './upload-load-file.service';

const USER = '11111111-1111-4111-8111-111111111111';
const OTHER = '99999999-9999-4999-8999-999999999999';
const CASE = '22222222-2222-4222-8222-222222222222';
const OTHER_CASE = '2bbbbbbb-2222-4222-8222-222222222222';
const SECTION = '33333333-3333-4333-8333-333333333333';
const UP = '44444444-4444-4444-8444-444444444444';
const UD1 = '55555555-5555-4555-8555-555555555555';
const UD2 = '66666666-6666-4666-8666-666666666666';
const ZIP = '77777777-7777-4777-8777-777777777777';
const LF = '88888888-8888-4888-8888-888888888888';
const DOC = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const FOLDER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const BLOG = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const SHA = 'ab'.repeat(32);
const caller = { userId: USER } as any;

type Header = { nLoadfileid: string; nCaseid: string; nSectionid: string; nOwnerid: string; cStatus: string; cName: string;
  cSha256: string; nBytes: string | number; nRows: number };

interface Options {
  enabled?: boolean;
  caseAdmin?: boolean;
  batch?: { nCaseid: string; nSectionid: string; nUserid: string } | null;
  files?: { nUDid: string; bZip: boolean }[];
  header?: Header | null;
  /** rows stored, as UploadLoadFileRow (nRowno, jValues) */
  stored?: { nRowno: number; jValues: any }[];
  refs?: Record<string, (params: any) => any>;
  /** the row found for a saved document */
  row?: { nRowno: number; jValues: any; cMatch: string; cDecision: string } | null;
  doc?: { nBundleid: string | null; nSectionid: string; cStatus: string } | null;
  changes?: { column_name: string; old_value: string | null; new_value: string | null }[];
  ended?: { nUDid: string; cStatus: string }[];
}

function header(over: Partial<Header> = {}): Header {
  return { nLoadfileid: LF, nCaseid: CASE, nSectionid: SECTION, nOwnerid: USER, cStatus: 'received', cName: 'index.xlsx',
    cSha256: SHA, nBytes: '1234', nRows: 2, ...over };
}

function setup(o: Options = {}) {
  const calls: { name: string; params: any }[] = [];
  const ref = (row: any) => ({ success: true, data: [[row]] });
  const defaults: Record<string, (p: any) => any> = {
    upload_loadfile_add: () => ref({ msg: 1, value: 'OK', nLoadfileid: LF, nVersion: 1 }),
    upload_loadfile_rows_add: (p) => ref({ msg: 1, value: 'OK', nAdded: p.jRows.length, nReceived: p.jRows.length, bComplete: false }),
    upload_loadfile_match: (p) => ref({ msg: 1, value: 'OK', cStatus: p.bLast ? (p.jRows.some((r: any) => r.cMatch === 'suggested') ? 'review' : 'checked') : 'received' }),
    upload_loadfile_decide: (p) => ref({ msg: 1, value: 'OK', cStatus: p.bConfirm ? 'confirmed' : 'review' }),
    upload_loadfile_applied: () => ref({ msg: 1, value: 'OK', nAdded: 1, nAlready: 0, cStatus: 'applying' }),
    admin_update_bundle_details: () => ref({ msg: 1, value: 'Updated', nChanged: 2, nBlogid: BLOG }),
    upload_loadfile_get: () => ref({ msg: 1, nLoadfileid: LF, cName: 'index.xlsx', cStatus: 'confirmed', nRows: 2, nReceived: 2,
      jMatch: { exact: 2 }, jDecision: { auto: 2 }, jApplied: { applied: 1 } }),
    upload_loadfile_rows: () => ({ success: true, data: [[
      { msg: 1, nRowno: 2, jValues: { relPath: 'a.pdf', nUDid: UD1, match: 'exact', values: { tab: '1' } }, cMatch: 'exact', cDecision: 'auto',
        nUDid: UD1, cEntryPath: null, jResults: [{ nBundledetailid: DOC, cResult: 'applied', nBlogid: BLOG }], nResultTotal: 3 },
      { msg: 1, nRowno: 3, jValues: { relPath: 'b.pdf', nUDid: UD2, match: 'exact', values: { tab: '2' } }, cMatch: 'exact', cDecision: 'auto',
        nUDid: UD2, cEntryPath: null, jResults: [], nResultTotal: 3 },
      { msg: 1, nRowno: 4, jValues: { relPath: 'c.pdf', nUDid: ZIP, match: 'exact', values: { tab: '3' } }, cMatch: 'exact', cDecision: 'auto',
        nUDid: ZIP, cEntryPath: 'x/c.pdf', jResults: [{ nBundledetailid: DOC, cResult: 'refused', cMessage: 'Case Admin rights required.' }], nResultTotal: 3 },
    ]] }),
  };
  const db = {
    executeRef: jest.fn(async (name: string, params: any) => {
      calls.push({ name, params });
      const handler = o.refs?.[name] ?? defaults[name];
      if (!handler) throw new Error(`unexpected procedure ${name}`);
      return handler(params);
    }),
    rowQuery: jest.fn(async (sql: string, params: any[]) => {
      if (/"TeamRelation"/.test(sql)) return { success: true, data: o.caseAdmin === false ? [] : [{ '?column?': 1 }] };
      if (/FROM "UploadMaster"/.test(sql)) return { success: true, data: o.batch === null ? [] : [o.batch ?? { nCaseid: CASE, nSectionid: SECTION, nUserid: USER }] };
      if (/FROM "UploadDetail" ud WHERE ud."nUPid"/.test(sql)) {
        const all = o.files ?? [{ nUDid: UD1, bZip: false }, { nUDid: UD2, bZip: false }, { nUDid: ZIP, bZip: true }];
        return { success: true, data: all.filter((f) => (params[1] as string[]).includes(f.nUDid)) };
      }
      if (/FROM "UploadDetail" ud\s+WHERE ud."nUDid" = ANY/.test(sql)) return { success: true, data: o.ended ?? [] };
      if (/FROM "UploadLoadFile" l/.test(sql)) return { success: true, data: o.header === null || o.header === undefined ? [] : [o.header] };
      if (/FROM "UploadLoadFileRow" r\s+WHERE r."nLoadfileid" = \$1::uuid AND r."nRowno" >/.test(sql)) {
        const after = Number(params[1]);
        return { success: true, data: (o.stored ?? []).filter((r) => r.nRowno > after).slice(0, Number(params[2])) };
      }
      if (/FROM "UploadLoadFileRow" r/.test(sql)) return { success: true, data: o.row ? [o.row] : [] };
      if (/FROM "BundleDetail"/.test(sql)) return { success: true, data: o.doc === null ? [] : [o.doc ?? { nBundleid: FOLDER, nSectionid: SECTION, cStatus: 'C' }] };
      if (/FROM "BatchlogDetail"/.test(sql)) return { success: true, data: o.changes ?? [{ column_name: 'Tab', old_value: null, new_value: '1' }] };
      throw new Error(`unexpected SQL ${sql}`);
    }),
  };
  const records = { enabled: o.enabled ?? true, warn: jest.fn(), info: jest.fn() };
  const service = new UploadLoadFileService(db as any, {} as any, records as any);
  service.retryDelayMs = 0;
  const named = (name: string) => calls.filter((c) => c.name === name).map((c) => c.params);
  return { service, db, records, calls, named };
}

function body(over: Record<string, unknown> = {}) {
  return {
    nCaseid: CASE, nUPid: UP, nSectionid: SECTION, fileName: 'index.xlsx', fileBytes: 1234, fileSha256: SHA.toUpperCase(),
    sheetName: 'Sheet1', nRowsTotal: 2,
    rows: [
      { rowNo: 2, relPath: 'Vol 1/a.pdf', nUDid: UD1, values: { tab: ' 1 ', exhibitNo: 'R-1', description: '', date: '2024-01-02', author: 'Smith', bundle: 'B1' } },
      { rowNo: 3, relPath: 'Vol 1/b.pdf', nUDid: UD2, match: 'confirmed', values: { tab: '2' } },
    ],
    ...over,
  };
}

describe('UploadLoadFileService.register', () => {
  beforeEach(() => jest.clearAllMocks());

  it('off: 404, nothing checked or asked', async () => {
    const { service, db } = setup({ enabled: false });
    await expect(service.register(body() as any, caller, false)).rejects.toBeInstanceOf(NotFoundException);
    expect(assertUploadCaseAccess).not.toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it.each([
    ['a bad case id', { nCaseid: 'x' }],
    ['a bad section id', { nSectionid: 'nope' }],
    ['no rows', { rows: [] }],
    ['rows not a list', { rows: 'a' }],
    ['more than 5,000 rows', { rows: Array.from({ length: 5001 }, (_, i) => ({ rowNo: i + 2, relPath: `f${i}.pdf`, nUDid: UD1, values: { tab: 'x' } })), nRowsTotal: 6000 }],
    ['more than 200,000 rows in all', { nRowsTotal: 200001 }],
    ['fewer rows in all than in this request', { nRowsTotal: 1 }],
    ['a file name that is not .xlsx or .csv', { fileName: 'index.xls' }],
    ['a file name with a folder in it', { fileName: 'a/index.xlsx' }],
    ['a checksum that is not SHA-256', { fileSha256: 'abc' }],
    ['a negative size', { fileBytes: -1 }],
    ['an unknown source', { source: 'server' }],
    ['a folder source without its place', { source: 'folder' }],
  ])('%s: 400, nothing asked', async (_label, over) => {
    const { service, db } = setup();
    await expect(service.register(body(over) as any, caller, false)).rejects.toBeInstanceOf(BadRequestException);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it.each([
    ['an unknown row key', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: {}, cPath: 'x' }, /Row 2/],
    ['an unknown detail', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: { name: 'x' } }, /Row 2: .*name/],
    ['a value that is not text', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: { tab: 5 } }, /Row 2/],
    ['a Tab over 50 characters', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: { tab: 'x'.repeat(51) } }, /Row 2: Tab can have at most 50 characters/],
    ['an Exhibit no. over 100', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: { exhibitNo: 'x'.repeat(101) } }, /Exhibit no\. can have at most 100/],
    ['a Description over 1,000', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: { description: 'x'.repeat(1001) } }, /Description can have at most 1000/],
    ['a Date over 250', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: { date: 'x'.repeat(251) } }, /Date can have at most 250/],
    ['an Author over 250', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: { author: 'x'.repeat(251) } }, /Author can have at most 250/],
    ['a Bundle over 50', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: { bundle: 'x'.repeat(51) } }, /Bundle can have at most 50/],
    ['no path', { rowNo: 2, relPath: '  ', nUDid: UD1, values: {} }, /Row 2: the path/],
    ['a path over 2,000', { rowNo: 2, relPath: 'a/'.repeat(1001), nUDid: UD1, values: {} }, /Row 2: the path/],
    ['an upload file that is not an id', { rowNo: 2, relPath: 'a.pdf', nUDid: 'x', values: {} }, /Row 2: .*upload file/],
    ['a path inside a ZIP with ..', { rowNo: 2, relPath: 'z.zip/../a.pdf', nUDid: ZIP, entryPath: '../a.pdf', values: {} }, /Row 2: .*inside the ZIP/],
    ['an unknown match', { rowNo: 2, relPath: 'a.pdf', nUDid: UD1, match: 'suggested', values: {} }, /Row 2/],
    ['a bad row number', { rowNo: 0, relPath: 'a.pdf', nUDid: UD1, values: {} }, /row number/],
  ])('%s: 400 naming the row, nothing asked', async (_label, row, words) => {
    const { service, db } = setup();
    const err = await service.register(body({ rows: [row], nRowsTotal: 1 }) as any, caller, false).catch((e) => e);
    expect(err).toBeInstanceOf(BadRequestException);
    expect(String(err.message)).toMatch(words);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('the same row number twice: 400', async () => {
    const { service } = setup();
    const rows = [{ rowNo: 2, relPath: 'a.pdf', nUDid: UD1, values: {} }, { rowNo: 2, relPath: 'b.pdf', nUDid: UD2, values: {} }];
    await expect(service.register(body({ rows }) as any, caller, false)).rejects.toThrow(/Row 2 is listed twice/);
  });

  it('checks the case, section and batch, the access limit and the upload permission first', async () => {
    const { service } = setup();
    await service.register(body() as any, caller, false);
    expect(assertUploadCaseAccess).toHaveBeenCalledWith(expect.anything(), USER, { nCaseid: CASE, nSectionid: SECTION, nUPids: [UP] });
    expect(assertUploadWithinLimit).toHaveBeenCalledWith(expect.anything(), expect.anything(), USER, { nCaseid: CASE });
    expect(assertUploadAllowed).toHaveBeenCalledWith(expect.anything(), USER, CASE);
  });

  it('neither a Case Admin of the case nor a Super Admin: 403 in plain words, nothing stored', async () => {
    const { service, db } = setup({ caseAdmin: false });
    const err = await service.register(body() as any, caller, false).catch((e) => e);
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.message).toBe(LOAD_FILE_NOT_ADMIN);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a Super Admin who is not a Case Admin of the case may', async () => {
    const { service, named } = setup({ caseAdmin: false });
    await service.register(body() as any, caller, true);
    expect(named('upload_loadfile_add')).toHaveLength(1);
  });

  it('not the person who started the batch: 403, nothing stored', async () => {
    const { service, db } = setup({ batch: { nCaseid: CASE, nSectionid: SECTION, nUserid: OTHER } });
    const err = await service.register(body() as any, caller, false).catch((e) => e);
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.message).toBe(LOAD_FILE_NOT_STARTER);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a batch of another section: 400, nothing stored', async () => {
    const { service, db } = setup({ batch: { nCaseid: CASE, nSectionid: FOLDER, nUserid: USER } });
    await expect(service.register(body() as any, caller, false)).rejects.toBeInstanceOf(BadRequestException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a file that is not one of this batch (another batch or case): 400 naming the row, nothing stored', async () => {
    const { service, db } = setup({ files: [{ nUDid: UD1, bZip: false }] });
    await expect(service.register(body() as any, caller, false)).rejects.toThrow(/Row 3: the file is not in this upload/);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a path inside a file that is not a ZIP: 400', async () => {
    const { service } = setup();
    const rows = [{ rowNo: 2, relPath: 'a.pdf/x.pdf', nUDid: UD1, entryPath: 'x.pdf', values: { tab: '1' } }];
    await expect(service.register(body({ rows, nRowsTotal: 1 }) as any, caller, false)).rejects.toThrow(/Row 2: only a ZIP/);
  });

  it('first part: adds the load file (no file stored), then its rows; not complete yet', async () => {
    const { service, named } = setup();
    const res = await service.register(body({ nRowsTotal: 5 }) as any, caller, false);
    expect(named('upload_loadfile_add')).toEqual([{
      nMasterid: USER, nCaseid: CASE, nUPid: UP, cName: 'index.xlsx', cType: 'xlsx', cSource: 'chosen', cInnerPath: null,
      cPath: `doc/case${CASE}/loadfiles/${UP}/load-file.xlsx`, cVersion: LOAD_FILE_STORAGE_VERSION, nBytes: 1234,
      cSha256: SHA, nRows: 5, jColumns: { sheet: 'Sheet1' }, cPathPrefix: null,
    }]);
    expect(named('upload_loadfile_rows_add')).toEqual([{ nMasterid: USER, nLoadfileid: LF, jRows: [
      { nRowno: 2, bFolder: false, cPathKey: 'Vol 1/a.pdf',
        jValues: { relPath: 'Vol 1/a.pdf', nUDid: UD1, entryPath: null, match: 'exact',
          values: { tab: '1', exhibitNo: 'R-1', date: '2024-01-02', author: 'Smith', bundle: 'B1' } } },
      { nRowno: 3, bFolder: false, cPathKey: 'Vol 1/b.pdf',
        jValues: { relPath: 'Vol 1/b.pdf', nUDid: UD2, entryPath: null, match: 'confirmed', values: { tab: '2' } } },
    ] }]);
    expect(named('upload_loadfile_match')).toHaveLength(0);
    expect(res).toEqual(expect.objectContaining({ msg: 1, nLoadfileid: LF, cStatus: 'received', nReceived: 2, nRowsTotal: 5, bComplete: false }));
  });

  it('a ZIP entry: stored with its path inside the ZIP, written the way the server reads it', async () => {
    const { service, named } = setup();
    const rows = [{ rowNo: 2, relPath: 'box.zip/Tab 1/a.pdf', nUDid: ZIP, entryPath: '\\Tab 1\\a.pdf', values: { tab: '1' } }];
    await service.register(body({ rows, nRowsTotal: 1 }) as any, caller, false);
    expect(named('upload_loadfile_rows_add')[0].jRows[0].jValues).toEqual(expect.objectContaining({ nUDid: ZIP, entryPath: 'Tab 1/a.pdf' }));
  });

  it('sent again (same load file, still receiving): no second load file, the rows again (harmless)', async () => {
    const { service, named } = setup({ header: header({ nRows: 5 }) });
    await service.register(body({ nRowsTotal: 5 }) as any, caller, false);
    expect(named('upload_loadfile_add')).toHaveLength(0);
    expect(named('upload_loadfile_rows_add')).toHaveLength(1);
  });

  it('a corrected load file before it was used: a new version (the procedure supersedes the earlier one)', async () => {
    const { service, named } = setup({ header: header({ cSha256: 'cd'.repeat(32), nRows: 2 }) });
    await service.register(body() as any, caller, false);
    expect(named('upload_loadfile_add')).toHaveLength(1);
  });

  it('last part: every row in -> matched (exact, confirmed suggestion, conflict) and confirmed', async () => {
    const stored = [
      { nRowno: 2, jValues: { relPath: 'a.pdf', nUDid: UD1, entryPath: null, match: 'exact', values: { tab: '1' } } },
      { nRowno: 3, jValues: { relPath: 'b.pdf', nUDid: UD2, entryPath: null, match: 'confirmed', values: { tab: '2' } } },
      { nRowno: 4, jValues: { relPath: 'z.zip/x/c.pdf', nUDid: ZIP, entryPath: 'x/c.pdf', match: 'exact', values: { tab: '3' } } },
      { nRowno: 5, jValues: { relPath: 'z.zip/x/c.pdf', nUDid: ZIP, entryPath: 'x/c.pdf', match: 'exact', values: { tab: '4' } } },
    ];
    const { service, named } = setup({
      header: header({ nRows: 4 }), stored,
      refs: { upload_loadfile_rows_add: () => ({ success: true, data: [[{ msg: 1, nAdded: 2, nReceived: 4, bComplete: true }]] }) },
    });
    const res = await service.register(body({ nRowsTotal: 4 }) as any, caller, false);
    expect(named('upload_loadfile_match')).toEqual([{ nMasterid: USER, nLoadfileid: LF, bLast: true, jRows: [
      { nRowno: 2, cMatch: 'exact', nUDid: UD1, cEntryPath: null },
      { nRowno: 3, cMatch: 'suggested', nUDid: UD2, cEntryPath: null },
      { nRowno: 4, cMatch: 'conflict' },
      { nRowno: 5, cMatch: 'conflict' },
    ] }]);
    expect(named('upload_loadfile_decide')).toEqual([{ nMasterid: USER, nLoadfileid: LF, cSource: 'upload-page', bConfirm: true,
      jRows: [{ nRowno: 3, cDecision: 'confirmed' }] }]);
    expect(res).toEqual(expect.objectContaining({ cStatus: 'confirmed', bComplete: true, nExact: 1, nConfirmed: 1, nConflict: 2 }));
  });

  it('every row exact: confirmed with no review rows', async () => {
    const stored = [{ nRowno: 2, jValues: { relPath: 'a.pdf', nUDid: UD1, entryPath: null, match: 'exact', values: { tab: '1' } } }];
    const { service, named } = setup({
      header: header({ nRows: 1 }), stored,
      refs: { upload_loadfile_rows_add: () => ({ success: true, data: [[{ msg: 1, nAdded: 1, nReceived: 1, bComplete: true }]] }) },
    });
    await service.register(body({ nRowsTotal: 1, rows: [body().rows[0]] }) as any, caller, false);
    expect(named('upload_loadfile_decide')).toEqual([expect.objectContaining({ bConfirm: true, jRows: [] })]);
  });

  it('already confirmed, the same load file sent again: 200, nothing stored again', async () => {
    const { service, named } = setup({ header: header({ cStatus: 'confirmed' }) });
    const res = await service.register(body() as any, caller, false);
    expect(named('upload_loadfile_add')).toHaveLength(0);
    expect(named('upload_loadfile_rows_add')).toHaveLength(0);
    expect(named('upload_loadfile_match')).toHaveLength(0);
    expect(res).toEqual(expect.objectContaining({ msg: 1, cStatus: 'confirmed', bAlready: true, bComplete: true }));
  });

  it('already confirmed, another load file: 409', async () => {
    const { service } = setup({ header: header({ cStatus: 'applying', cSha256: 'cd'.repeat(32) }) });
    await expect(service.register(body() as any, caller, false)).rejects.toBeInstanceOf(ConflictException);
  });

  it('the upload was cancelled: 409', async () => {
    const { service } = setup({ header: header({ cStatus: 'cancelled' }) });
    await expect(service.register(body() as any, caller, false)).rejects.toThrow(/cancelled or has expired/);
  });

  it('a row already received with other values: 409 with the procedure\'s words', async () => {
    const { service } = setup({ header: header(), refs: {
      upload_loadfile_rows_add: () => ({ success: true, data: [[{ msg: -1, value: 'Item 1: row 2 was already received with other values.' }]] }),
    } });
    const err = await service.register(body() as any, caller, false).catch((e) => e);
    expect(err).toBeInstanceOf(ConflictException);
    expect(err.message).toMatch(/already received with other values/);
  });

  it('the procedure refuses the person: 403', async () => {
    const { service } = setup({ refs: {
      upload_loadfile_add: () => ({ success: true, data: [[{ msg: -1, value: 'Only the person who started this upload can give it a load file.' }]] }),
    } });
    await expect(service.register(body() as any, caller, false)).rejects.toBeInstanceOf(ForbiddenException);
  });

  it('the database fails: 503 (try again)', async () => {
    const { service } = setup({ refs: { upload_loadfile_add: () => ({ success: false, error: 'down' }) } });
    await expect(service.register(body() as any, caller, false)).rejects.toBeInstanceOf(ServiceUnavailableException);
  });
});

describe('UploadLoadFileService.applySaved', () => {
  const saved = (over: Record<string, unknown> = {}) => ({
    nCaseid: CASE, nUPid: UP, nUDid: UD1, nBundledetailid: DOC, nMasterid: USER, cPath: `doc/case${CASE}/a.pdf`, ...over,
  });
  const row = (values: Record<string, string>, over: Record<string, unknown> = {}) => ({
    nRowno: 2, jValues: { relPath: 'a.pdf', nUDid: UD1, entryPath: null, match: 'exact', values }, cMatch: 'exact', cDecision: 'auto', ...over,
  });
  const confirmed = header({ cStatus: 'confirmed' });

  beforeEach(() => jest.clearAllMocks());

  it('off: nothing asked', async () => {
    const { service, db } = setup({ enabled: false });
    await service.applySaved(saved() as any);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('no load file for the batch: nothing written, and the answer is kept for a while', async () => {
    const { service, db, named } = setup({ header: null });
    await service.applySaved(saved() as any);
    await service.applySaved(saved({ nBundledetailid: FOLDER }) as any);
    expect(named('admin_update_bundle_details')).toHaveLength(0);
    expect(db.rowQuery.mock.calls.filter(([sql]) => /FROM "UploadLoadFile" l/.test(sql))).toHaveLength(1);
  });

  it('load file not confirmed yet: nothing written', async () => {
    const { service, named } = setup({ header: header({ cStatus: 'received' }), row: row({ tab: '1' }) });
    await service.applySaved(saved() as any);
    expect(named('admin_update_bundle_details')).toHaveLength(0);
  });

  it('the load file is of another case: nothing written', async () => {
    const { service, named } = setup({ header: header({ cStatus: 'confirmed', nCaseid: OTHER_CASE }), row: row({ tab: '1' }) });
    await service.applySaved(saved() as any);
    expect(named('admin_update_bundle_details')).toHaveLength(0);
  });

  it('no row for this document: nothing written (uploaded without details)', async () => {
    const { service, named } = setup({ header: confirmed, row: null });
    await service.applySaved(saved() as any);
    expect(named('admin_update_bundle_details')).toHaveLength(0);
    expect(named('upload_loadfile_applied')).toHaveLength(0);
  });

  it('a row not accepted (rejected / pending): nothing written', async () => {
    const { service, named } = setup({ header: confirmed, row: row({ tab: '1' }, { cDecision: 'rejected' }) });
    await service.applySaved(saved() as any);
    expect(named('admin_update_bundle_details')).toHaveLength(0);
  });

  it('writes only the non-empty values through the Batch file path, as the uploader, and records "applied" with old -> new', async () => {
    const { service, named, db } = setup({ header: confirmed, row: row({ tab: '1', exhibitNo: 'R-1', description: 'A letter', date: '2024-01-02', author: 'Smith', bundle: 'B1' }) });
    await service.applySaved(saved() as any);
    expect(named('admin_update_bundle_details')).toEqual([{
      nCaseid: CASE, nSectionid: SECTION, nMasterid: USER, cSource: 'Load file: index.xlsx',
      jFiles: [{ nBundledetailid: DOC, cTab: '1', cExhibitno: 'R-1', cDescription: 'A letter', dIntrestDt: '2024-01-02', cAuthor: 'Smith' }],
      jFolders: [{ nBundleid: FOLDER, cBundletag: 'B1' }],
    }]);
    expect(db.rowQuery.mock.calls.find(([sql]) => /FROM "UploadLoadFileRow" r/.test(sql))?.[1]).toEqual([LF, UD1, null]);
    expect(named('upload_loadfile_applied')).toEqual([{ nMasterid: USER, nLoadfileid: LF, bLast: false, jResults: [{
      nRowno: 2, nBundledetailid: DOC, cResult: 'applied', cMessage: null, nBlogid: BLOG,
      jChanges: [{ field: 'Tab', old: null, new: '1' }],
    }] }]);
  });

  it('a value that is only a folder reference, with no folder: skipped, nothing written', async () => {
    const { service, named } = setup({ header: confirmed, row: row({ bundle: 'B1' }), doc: { nBundleid: null, nSectionid: SECTION, cStatus: 'C' } });
    await service.applySaved(saved() as any);
    expect(named('admin_update_bundle_details')).toHaveLength(0);
    expect(named('upload_loadfile_applied')[0].jResults[0]).toEqual(expect.objectContaining({ cResult: 'skipped', cMessage: expect.stringMatching(/not in a folder/) }));
  });

  it('nothing changed: "unchanged"', async () => {
    const { service, named } = setup({ header: confirmed, row: row({ tab: '1' }), refs: {
      admin_update_bundle_details: () => ({ success: true, data: [[{ msg: 1, value: 'Updated', nChanged: 0, nBlogid: null }]] }),
    } });
    await service.applySaved(saved() as any);
    expect(named('upload_loadfile_applied')[0].jResults[0]).toEqual(expect.objectContaining({ cResult: 'unchanged', nBlogid: null }));
  });

  it('the write is refused (no longer a Case Admin, document not ready): "refused" with the words', async () => {
    const { service, named } = setup({ header: confirmed, row: row({ tab: '1' }), refs: {
      admin_update_bundle_details: () => ({ success: true, data: [[{ msg: -1, value: 'Case Admin rights required.' }]] }),
    } });
    await service.applySaved(saved() as any);
    expect(named('upload_loadfile_applied')[0].jResults[0]).toEqual(expect.objectContaining({ cResult: 'refused', cMessage: 'Case Admin rights required.' }));
  });

  it('the write fails: "failed", nothing thrown', async () => {
    const { service, named } = setup({ header: confirmed, row: row({ tab: '1' }), refs: {
      admin_update_bundle_details: () => { throw new Error('connection lost'); },
    } });
    await expect(service.applySaved(saved() as any)).resolves.toBeUndefined();
    expect(named('upload_loadfile_applied')[0].jResults[0]).toEqual(expect.objectContaining({ cResult: 'failed', cMessage: expect.stringMatching(/could not be written/) }));
  });

  it('a ZIP entry: the row of that ZIP and that path inside it', async () => {
    const { service, db } = setup({ header: confirmed, row: row({ tab: '1' }) });
    await service.applySaved(saved({ nUDid: ZIP, cEntryPath: 'Tab 1\\a.pdf' }) as any);
    expect(db.rowQuery.mock.calls.find(([sql]) => /FROM "UploadLoadFileRow" r/.test(sql))?.[1]).toEqual([LF, ZIP, 'Tab 1/a.pdf']);
  });

  it('the result could not be recorded because the stored file was not written yet: tried once more', async () => {
    let n = 0;
    const { service, named } = setup({ header: confirmed, row: row({ tab: '1' }), refs: {
      upload_loadfile_applied: () => ({ success: true, data: [[n++ === 0
        ? { msg: -1, value: 'Item 1: the document did not come from the file this row was matched to.' }
        : { msg: 1, nAdded: 1 }]] }),
    } });
    await service.applySaved(saved() as any);
    expect(named('upload_loadfile_applied')).toHaveLength(2);
  });

  it('the database is down: nothing thrown, a warning', async () => {
    const { service, db, records } = setup({ header: confirmed });
    db.rowQuery.mockRejectedValue(new Error('down'));
    await expect(service.applySaved(saved() as any)).resolves.toBeUndefined();
    expect(records.warn).toHaveBeenCalled();
  });
});

describe('UploadLoadFileService.results', () => {
  beforeEach(() => jest.clearAllMocks());
  const query = { nCaseid: CASE, nUPid: UP };

  it('off: 404', async () => {
    const { service } = setup({ enabled: false });
    await expect(service.results(query as any, caller, false)).rejects.toBeInstanceOf(NotFoundException);
  });

  it('not the starter, not a Case Admin, not a Super Admin: 403', async () => {
    const { service } = setup({ caseAdmin: false, batch: { nCaseid: CASE, nSectionid: SECTION, nUserid: OTHER } });
    await expect(service.results(query as any, caller, false)).rejects.toBeInstanceOf(ForbiddenException);
  });

  it('no load file for the batch: 200 with none', async () => {
    const { service } = setup({ refs: { upload_loadfile_get: () => ({ success: true, data: [[]] }) } });
    await expect(service.results(query as any, caller, false)).resolves.toEqual(expect.objectContaining({ msg: 1, loadFile: null, rows: [] }));
  });

  it('the rows with their state: filled / waiting / no file / failed, and the counts', async () => {
    const { service, named } = setup({ ended: [{ nUDid: UD2, cStatus: 'X' }] });
    const res: any = await service.results({ ...query, nPage: 1, nPageSize: 50 } as any, caller, false);
    expect(named('upload_loadfile_rows')[0]).toEqual(expect.objectContaining({ cView: 'case', nCaseid: CASE, nLoadfileid: LF, nPage: 1, nPageSize: 50 }));
    expect(res.loadFile).toEqual(expect.objectContaining({ nLoadfileid: LF, cStatus: 'confirmed', jApplied: { applied: 1 } }));
    expect(res.nTotal).toBe(3);
    expect(res.rows.map((r: any) => [r.rowNo, r.state])).toEqual([[2, 'filled'], [3, 'no-file'], [4, 'failed']]);
    expect(res.rows[2]).toEqual(expect.objectContaining({ relPath: 'c.pdf', entryPath: 'x/c.pdf', message: 'Case Admin rights required.' }));
  });
});

describe('normalizeEntryPath', () => {
  it.each([
    ['Tab 1/a.pdf', 'Tab 1/a.pdf'],
    ['\\Tab 1\\a.pdf', 'Tab 1/a.pdf'],
    ['./Tab 1//a.pdf/', 'Tab 1/a.pdf'],
    ['', null],
    [null, null],
  ])('%p -> %p', (input, out) => {
    expect(normalizeEntryPath(input as any)).toBe(out);
  });
});
