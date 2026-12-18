/**
 * Original load file (owner decision D1, 2026-12-18; migration 18a), behind UPLOAD_RECORDS_ENABLED (404 while off).
 *  - keep (POST upload/load-file-original): only the person who started the batch, in a case they may upload to; one
 *    .xlsx / .csv of at most 25 MB whose content is what its extension says; stored once in the bucket at
 *    cases/<case>/uploads/<batch>/load-file/<random uuid>.<type> with its SHA-256; sending it again stores nothing new;
 *  - list (GET upload/load-file-original/list) and download (GET upload/load-file-original/download): a Case Admin of
 *    the case or a Super Admin only; the bucket key never leaves the server.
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

import { ForbiddenException, NotFoundException, ServiceUnavailableException } from '@nestjs/common';
import { createHash } from 'crypto';
import { Readable } from 'stream';
import * as ExcelJS from 'exceljs';
import { assertUploadCaseAccess, assertUploadWithinLimit } from '../../auth/upload-access';
import { assertUploadAllowed } from '@app/global/utility/module-permission/module-permission';
import {
  ORIGINAL_NOT_ADMIN, ORIGINAL_NOT_STARTER, UploadLoadFileOriginalService,
} from './upload-load-file-original.service';
import { LOAD_FILE_ORIGINAL_MAX_BYTES } from './load-file-original';

const USER = '11111111-1111-4111-8111-111111111111';
const OTHER = '99999999-9999-4999-8999-999999999999';
const CASE = '22222222-2222-4222-8222-222222222222';
const OTHER_CASE = '2bbbbbbb-2222-4222-8222-222222222222';
const SECTION = '33333333-3333-4333-8333-333333333333';
const UP = '44444444-4444-4444-8444-444444444444';
const ORIG = '55555555-5555-4555-8555-555555555555';
const LF = '88888888-8888-4888-8888-888888888888';
const KEY_RE = new RegExp(`^cases/${CASE}/uploads/${UP}/load-file/[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\\.(xlsx|csv)$`);
const caller = { userId: USER } as any;
const CSV = Buffer.from('Path,Tab\r\nVol 1/a.pdf,1\r\n');
const sha = (b: Buffer) => createHash('sha256').update(b).digest('hex');

let XLSX: Buffer;
beforeAll(async () => {
  const book = new ExcelJS.Workbook();
  book.addWorksheet('Index').addRow(['Path', 'Tab']);
  XLSX = Buffer.from(await book.xlsx.writeBuffer());
});

function file(buffer: Buffer, originalname = 'Index.csv', withSha = true): any {
  return { fieldname: 'file', originalname, buffer, size: buffer.length, ...(withSha ? { sha256: sha(buffer) } : {}) };
}

interface Options {
  enabled?: boolean;
  caseAdmin?: boolean;
  batch?: { nCaseid: string; nSectionid: string; nUserid: string } | null;
  refs?: Record<string, (params: any) => any>;
  put?: () => any;
  open?: () => any;
}

function setup(o: Options = {}) {
  const calls: { name: string; params: any }[] = [];
  const ref = (...rows: any[]) => ({ success: true, data: [rows] });
  const defaults: Record<string, (p: any) => any> = {
    upload_loadfile_original_add: (p) => ref({ msg: 1, value: 'OK', nOriginalid: ORIG, nLoadfileid: LF, cKey: p.cKey, cStatus: 'pending', bNew: true }),
    upload_loadfile_original_stored: () => ref({ msg: 1, value: 'OK', bAlready: false }),
    upload_loadfile_original_list: () => ref({ msg: 1, value: 'OK', nOriginalid: ORIG, nLoadfileid: LF, nVersion: 2, cName: 'Index.csv',
      cType: 'csv', nBytes: '27', cSha256: 'ab'.repeat(32), nUploaderid: USER, dStoredDt: '2026-12-18T10:00:00.000Z' }),
    upload_loadfile_original_open: () => ref({ msg: 1, value: 'OK', nOriginalid: ORIG, cKey: `cases/${CASE}/uploads/${UP}/load-file/0f0e0d0c-0b0a-4908-8706-050403020100.csv`,
      cName: 'Index.csv', cType: 'csv', nBytes: '5', cSha256: 'ab'.repeat(32) }),
  };
  const db = {
    executeRef: jest.fn(async (name: string, params: any) => {
      calls.push({ name, params });
      const handler = o.refs?.[name] ?? defaults[name];
      if (!handler) throw new Error(`unexpected procedure ${name}`);
      return handler(params);
    }),
    rowQuery: jest.fn(async (sql: string) => {
      if (/"TeamRelation"/.test(sql)) return { success: true, data: o.caseAdmin ? [{ '?column?': 1 }] : [] };
      if (/FROM "UploadMaster"/.test(sql)) return { success: true, data: o.batch === null ? [] : [o.batch ?? { nCaseid: CASE, nSectionid: SECTION, nUserid: USER }] };
      throw new Error(`unexpected SQL ${sql}`);
    }),
  };
  const records = { enabled: o.enabled ?? true, warn: jest.fn(), info: jest.fn() };
  const storage = {
    putOnce: jest.fn(async () => (o.put ? o.put() : { already: false, version: '"etag-1"' })),
    open: jest.fn(async () => (o.open ? o.open() : { stream: Readable.from([Buffer.from('hello')]), length: 5 })),
  };
  const gate = { check: jest.fn() };
  const service = new UploadLoadFileOriginalService(db as any, gate as any, records as any, storage as any);
  const named = (name: string) => calls.filter((c) => c.name === name).map((c) => c.params);
  return { service, db, storage, named, calls };
}

const body = (over: Record<string, unknown> = {}) => ({ nCaseid: CASE, nUPid: UP, fileName: 'Index.csv', ...over });

beforeEach(() => jest.clearAllMocks());

describe('keep (POST upload/load-file-original)', () => {
  it('switch off: 404, nothing asked', async () => {
    const { service, db, storage } = setup({ enabled: false });
    await expect(service.keep(file(CSV), body(), caller)).rejects.toBeInstanceOf(NotFoundException);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(storage.putOnce).not.toHaveBeenCalled();
  });

  it.each([
    ['no case', body({ nCaseid: undefined })],
    ['a case that is not a uuid', body({ nCaseid: '1; drop table x' })],
    ['a batch that is not a uuid', body({ nUPid: '../x' })],
  ])('%s: 400', async (_what, b) => {
    const { service, storage } = setup();
    await expect(service.keep(file(CSV), b, caller)).rejects.toMatchObject({ status: 400 });
    expect(storage.putOnce).not.toHaveBeenCalled();
  });

  it('no file: 400', async () => {
    const { service } = setup();
    await expect(service.keep(undefined as any, body(), caller)).rejects.toMatchObject({ status: 400 });
  });

  it('an empty file: 400', async () => {
    const { service, storage } = setup();
    await expect(service.keep(file(Buffer.alloc(0)), body(), caller)).rejects.toMatchObject({ status: 400 });
    expect(storage.putOnce).not.toHaveBeenCalled();
  });

  it('more than 25 MB: 413', async () => {
    const { service, storage } = setup();
    const big = { ...file(Buffer.from('x')), size: LOAD_FILE_ORIGINAL_MAX_BYTES + 1 };
    await expect(service.keep(big, body(), caller)).rejects.toMatchObject({ status: 413 });
    expect(storage.putOnce).not.toHaveBeenCalled();
  });

  it.each([
    ['a name with a folder', '../../Index.csv', 400],
    ['a name with a line break', 'Index\r\n.csv', 400],
    ['another type (.pdf)', 'Index.pdf', 415],
    ['an old .xls', 'Index.xls', 415],
  ])('%s: %i, nothing stored', async (_what, fileName, status) => {
    const { service, storage, db } = setup();
    await expect(service.keep(file(CSV), body({ fileName }), caller)).rejects.toMatchObject({ status });
    expect(storage.putOnce).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('the name comes from the form field (UTF-8), else from the file part', async () => {
    const a = setup();
    await a.service.keep(file(CSV, 'garbled.csv'), body({ fileName: 'Pièces.csv' }), caller);
    expect(a.named('upload_loadfile_original_add')[0].cName).toBe('Pièces.csv');
    const b = setup();
    await b.service.keep(file(CSV, 'Part name.csv'), body({ fileName: undefined }), caller);
    expect(b.named('upload_loadfile_original_add')[0].cName).toBe('Part name.csv');
  });

  it.each([
    ['text named .xlsx', CSV, 'Index.xlsx'],
    ['a workbook named .csv', 'XLSX', 'Index.csv'],
    ['a PDF named .csv', Buffer.concat([Buffer.from('%PDF-1.7\n'), Buffer.from([0, 1, 2, 3])]), 'Index.csv'],
  ])('content that is not what the extension says (%s): 415, nothing stored', async (_what, bytes, fileName) => {
    const { service, storage, db } = setup();
    const buffer = bytes === 'XLSX' ? XLSX : bytes as Buffer;
    await expect(service.keep(file(buffer, fileName), body({ fileName }), caller)).rejects.toMatchObject({ status: 415 });
    expect(storage.putOnce).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('checks the case like the other upload routes: membership with the batch, access limit, upload permission', async () => {
    const { service } = setup();
    await service.keep(file(CSV), body(), caller);
    expect(assertUploadCaseAccess).toHaveBeenCalledWith(expect.anything(), USER, { nCaseid: CASE, nUPids: [UP] });
    expect(assertUploadWithinLimit).toHaveBeenCalledWith(expect.anything(), expect.anything(), USER, { nCaseid: CASE });
    expect(assertUploadAllowed).toHaveBeenCalledWith(expect.anything(), USER, CASE);
  });

  it('a case the caller may not use: 403, nothing stored', async () => {
    (assertUploadCaseAccess as jest.Mock).mockRejectedValueOnce(new ForbiddenException('You are not permitted to use this case'));
    const { service, storage, db } = setup();
    await expect(service.keep(file(CSV), body(), caller)).rejects.toMatchObject({ status: 403 });
    expect(storage.putOnce).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('someone else\'s upload: 403, nothing stored', async () => {
    const { service, storage, db } = setup({ batch: { nCaseid: CASE, nSectionid: SECTION, nUserid: OTHER } });
    await expect(service.keep(file(CSV), body(), caller)).rejects.toThrow(ORIGINAL_NOT_STARTER);
    expect(storage.putOnce).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('an upload of another case, or none: 403', async () => {
    for (const batch of [{ nCaseid: OTHER_CASE, nSectionid: SECTION, nUserid: USER }, null]) {
      const { service, storage } = setup({ batch });
      await expect(service.keep(file(CSV), body(), caller)).rejects.toMatchObject({ status: 403 });
      expect(storage.putOnce).not.toHaveBeenCalled();
    }
  });

  it('stores it once: key with a random uuid, SHA-256 and size recorded, then marked stored; the key is not answered', async () => {
    const { service, storage, named } = setup();
    const out = await service.keep(file(CSV), body(), caller);
    const [add] = named('upload_loadfile_original_add');
    expect(add).toEqual({ nMasterid: USER, nCaseid: CASE, nUPid: UP, cName: 'Index.csv', cType: 'csv', nBytes: CSV.length,
      cSha256: sha(CSV), cKey: expect.stringMatching(KEY_RE) });
    expect(storage.putOnce).toHaveBeenCalledWith(add.cKey, CSV, 'text/csv');
    expect(named('upload_loadfile_original_stored')).toEqual([{ nMasterid: USER, nOriginalid: ORIG, nBytes: CSV.length, cVersion: '"etag-1"' }]);
    expect(out).toEqual({ msg: 1, nOriginalid: ORIG, bAlready: false, cName: 'Index.csv', nBytes: CSV.length, cSha256: sha(CSV) });
    expect(JSON.stringify(out)).not.toContain('cases/');
  });

  it('an .xlsx goes with the workbook content type', async () => {
    const { service, storage, named } = setup();
    await service.keep(file(XLSX, 'Index.xlsx'), body({ fileName: 'Index.xlsx' }), caller);
    expect(named('upload_loadfile_original_add')[0]).toMatchObject({ cType: 'xlsx', cKey: expect.stringMatching(/\.xlsx$/) });
    expect(storage.putOnce).toHaveBeenCalledWith(expect.stringMatching(KEY_RE), XLSX,
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  });

  it('computes the SHA-256 itself when the upload storage did not', async () => {
    const { service, named } = setup();
    await service.keep(file(CSV, 'Index.csv', false), body(), caller);
    expect(named('upload_loadfile_original_add')[0].cSha256).toBe(sha(CSV));
  });

  it('each new original gets its own random key', async () => {
    const { service, named } = setup();
    await service.keep(file(CSV), body(), caller);
    await service.keep(file(CSV), body(), caller);
    const [a, b] = named('upload_loadfile_original_add').map((p) => p.cKey);
    expect(a).toMatch(KEY_RE);
    expect(b).toMatch(KEY_RE);
    expect(a).not.toBe(b);
  });

  it('sent again after it was stored (same batch, same SHA-256): nothing put, nothing marked, bAlready', async () => {
    const { service, storage, named } = setup({ refs: {
      upload_loadfile_original_add: () => ({ success: true, data: [[{ msg: 1, value: 'OK', nOriginalid: ORIG, nLoadfileid: LF,
        cKey: `cases/${CASE}/uploads/${UP}/load-file/0f0e0d0c-0b0a-4908-8706-050403020100.csv`, cStatus: 'stored', bNew: false }]] }),
    } });
    const out = await service.keep(file(CSV), body(), caller);
    expect(storage.putOnce).not.toHaveBeenCalled();
    expect(named('upload_loadfile_original_stored')).toEqual([]);
    expect(out).toMatchObject({ msg: 1, nOriginalid: ORIG, bAlready: true });
  });

  it('sent again while still pending (the first try stopped half way): the row\'s OWN key is used, not a new one', async () => {
    const own = `cases/${CASE}/uploads/${UP}/load-file/0f0e0d0c-0b0a-4908-8706-050403020100.csv`;
    const { service, storage, named } = setup({ refs: {
      upload_loadfile_original_add: () => ({ success: true, data: [[{ msg: 1, value: 'OK', nOriginalid: ORIG, nLoadfileid: LF,
        cKey: own, cStatus: 'pending', bNew: false }]] }),
    } });
    await service.keep(file(CSV), body(), caller);
    expect(storage.putOnce).toHaveBeenCalledWith(own, CSV, 'text/csv');
    expect(named('upload_loadfile_original_stored')).toHaveLength(1);
  });

  it('the database answers a key outside the form: 503, nothing put', async () => {
    const { service, storage } = setup({ refs: {
      upload_loadfile_original_add: () => ({ success: true, data: [[{ msg: 1, nOriginalid: ORIG, cKey: 'doc/other.csv', cStatus: 'pending', bNew: false }]] }),
    } });
    await expect(service.keep(file(CSV), body(), caller)).rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(storage.putOnce).not.toHaveBeenCalled();
  });

  it('two sends of the same batch at once run one after the other', async () => {
    let inFlight = 0;
    let most = 0;
    const { service } = setup({ put: () => new Promise((resolve) => {
      inFlight += 1; most = Math.max(most, inFlight);
      setTimeout(() => { inFlight -= 1; resolve({ already: false, version: 'v' }); }, 5);
    }) });
    await Promise.all([service.keep(file(CSV), body(), caller), service.keep(file(CSV), body(), caller)]);
    expect(most).toBe(1);
  });

  it.each([
    ['No load file of this upload has this content: the load file must be sent first.', 409],
    ['Only the person who started this upload can give its original load file.', 403],
    ['Case access required.', 403],
  ])('refused by the database (%s): %i, nothing put', async (value, status) => {
    const { service, storage } = setup({ refs: { upload_loadfile_original_add: () => ({ success: true, data: [[{ msg: -1, value }]] }) } });
    const error: any = await service.keep(file(CSV), body(), caller).catch((e) => e);
    expect(error.status).toBe(status);
    expect(error.message).toBe(value);
    expect(storage.putOnce).not.toHaveBeenCalled();
  });

  it('the bucket fails: 503, not marked stored', async () => {
    const { service, named } = setup({ put: () => { throw new ServiceUnavailableException('The original load file could not be stored. Try again.'); } });
    await expect(service.keep(file(CSV), body(), caller)).rejects.toMatchObject({ status: 503 });
    expect(named('upload_loadfile_original_stored')).toEqual([]);
  });

  it('the database fails: 503', async () => {
    const { service } = setup({ refs: { upload_loadfile_original_add: () => { throw new Error('connection reset'); } } });
    await expect(service.keep(file(CSV), body(), caller)).rejects.toMatchObject({ status: 503 });
  });
});

describe('list (GET upload/load-file-original/list)', () => {
  const q = (over: Record<string, unknown> = {}) => ({ nCaseid: CASE, nUPid: UP, ...over });

  it('switch off: 404', async () => {
    const { service } = setup({ enabled: false });
    await expect(service.list(q(), caller, true)).rejects.toBeInstanceOf(NotFoundException);
  });

  it('ids that are not uuids: 400', async () => {
    const { service } = setup({ caseAdmin: true });
    await expect(service.list(q({ nUPid: 'x' }), caller, false)).rejects.toMatchObject({ status: 400 });
  });

  it('a member who is not a Case Admin (the uploader included): 403, nothing read', async () => {
    const { service, db } = setup({ caseAdmin: false });
    await expect(service.list(q(), caller, false)).rejects.toThrow(ORIGINAL_NOT_ADMIN);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a Case Admin of the case: the stored originals, never a key', async () => {
    const { service, named } = setup({ caseAdmin: true });
    const out = await service.list(q(), caller, false);
    expect(assertUploadCaseAccess).toHaveBeenCalledWith(expect.anything(), USER, { nCaseid: CASE, nUPids: [UP] });
    expect(assertUploadWithinLimit).toHaveBeenCalledWith(expect.anything(), expect.anything(), USER, { nCaseid: CASE }, false);
    expect(named('upload_loadfile_original_list')).toEqual([{ nMasterid: USER, nCaseid: CASE, nUPid: UP }]);
    expect(out).toEqual({ msg: 1, originals: [{ nOriginalid: ORIG, nLoadfileid: LF, nVersion: 2, cName: 'Index.csv', cType: 'csv',
      nBytes: 27, cSha256: 'ab'.repeat(32), dStoredDt: '2026-12-18T10:00:00.000Z' }] });
    expect(JSON.stringify(out)).not.toContain('cKey');
  });

  it('a Super Admin: allowed without being a Case Admin', async () => {
    const { service, db } = setup({ caseAdmin: false });
    const out = await service.list(q(), caller, true);
    expect(out.originals).toHaveLength(1);
    expect(db.rowQuery).not.toHaveBeenCalledWith(expect.stringMatching(/TeamRelation/), expect.anything());
  });

  it('none kept: an empty list', async () => {
    const { service } = setup({ caseAdmin: true, refs: { upload_loadfile_original_list: () => ({ success: true, data: [[]] }) } });
    expect(await service.list(q(), caller, false)).toEqual({ msg: 1, originals: [] });
  });

  it('the batch is not in the case: 403 (case access with the batch)', async () => {
    (assertUploadCaseAccess as jest.Mock).mockRejectedValueOnce(new ForbiddenException('You are not permitted to use this case'));
    const { service, db } = setup({ caseAdmin: true });
    await expect(service.list(q({ nCaseid: OTHER_CASE }), caller, true)).rejects.toMatchObject({ status: 403 });
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('refused by the database: 403', async () => {
    const { service } = setup({ caseAdmin: true, refs: { upload_loadfile_original_list: () => ({ success: true, data: [[{ msg: -1,
      value: 'Only a Case Admin of this case or a Super Admin can see the original load file.' }]] }) } });
    await expect(service.list(q(), caller, false)).rejects.toMatchObject({ status: 403 });
  });

  it('the rights check fails: 503', async () => {
    const { service, db } = setup();
    db.rowQuery.mockImplementationOnce(async () => { throw new Error('down'); });
    await expect(service.list(q(), caller, false)).rejects.toMatchObject({ status: 503 });
  });
});

describe('download (GET upload/load-file-original/download)', () => {
  const q = (over: Record<string, unknown> = {}) => ({ nCaseid: CASE, nUPid: UP, ...over });

  it('switch off: 404', async () => {
    const { service } = setup({ enabled: false });
    await expect(service.download(q(), caller, true)).rejects.toBeInstanceOf(NotFoundException);
  });

  it('not a Case Admin nor a Super Admin: 403, nothing opened', async () => {
    const { service, storage, db } = setup({ caseAdmin: false });
    await expect(service.download(q(), caller, false)).rejects.toThrow(ORIGINAL_NOT_ADMIN);
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(storage.open).not.toHaveBeenCalled();
  });

  it('a Case Admin: the file streamed from the bucket, with its name, type and size', async () => {
    const { service, storage, named } = setup({ caseAdmin: true });
    const out = await service.download(q({ nOriginalid: ORIG }), caller, false);
    expect(named('upload_loadfile_original_open')).toEqual([{ nMasterid: USER, nCaseid: CASE, nUPid: UP, nOriginalid: ORIG }]);
    expect(storage.open).toHaveBeenCalledWith(expect.stringMatching(KEY_RE));
    expect(out).toMatchObject({ cName: 'Index.csv', contentType: 'text/csv', length: 5 });
    expect(out).not.toHaveProperty('cKey');
    const chunks: Buffer[] = [];
    for await (const c of out.stream) chunks.push(Buffer.from(c));
    expect(Buffer.concat(chunks).toString()).toBe('hello');
  });

  it('a Super Admin: allowed; the newest original when none is named', async () => {
    const { service, named } = setup({ caseAdmin: false });
    await service.download(q(), caller, true);
    expect(named('upload_loadfile_original_open')).toEqual([{ nMasterid: USER, nCaseid: CASE, nUPid: UP, nOriginalid: null }]);
  });

  it('an original id that is not a uuid: 400', async () => {
    const { service } = setup({ caseAdmin: true });
    await expect(service.download(q({ nOriginalid: 'x' }), caller, false)).rejects.toMatchObject({ status: 400 });
  });

  it('none kept: 404', async () => {
    const { service, storage } = setup({ caseAdmin: true, refs: { upload_loadfile_original_open: () => ({ success: true, data: [[{ msg: -1, value: 'Original load file not found.' }]] }) } });
    await expect(service.download(q(), caller, false)).rejects.toMatchObject({ status: 404 });
    expect(storage.open).not.toHaveBeenCalled();
  });

  it('refused by the database: 403', async () => {
    const { service } = setup({ caseAdmin: true, refs: { upload_loadfile_original_open: () => ({ success: true, data: [[{ msg: -1,
      value: 'Only a Case Admin of this case or a Super Admin can download the original load file.' }]] }) } });
    await expect(service.download(q(), caller, false)).rejects.toMatchObject({ status: 403 });
  });

  it('the object is missing in the bucket: 404', async () => {
    const { service } = setup({ caseAdmin: true, open: () => { throw new NotFoundException('The original load file is not in storage.'); } });
    await expect(service.download(q(), caller, false)).rejects.toMatchObject({ status: 404 });
  });

  it('the batch is not in the case: 403 before anything is read', async () => {
    (assertUploadCaseAccess as jest.Mock).mockRejectedValueOnce(new ForbiddenException('You are not permitted to use this case'));
    const { service, db, storage } = setup({ caseAdmin: true });
    await expect(service.download(q({ nCaseid: OTHER_CASE }), caller, true)).rejects.toMatchObject({ status: 403 });
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(storage.open).not.toHaveBeenCalled();
  });

  it('a key from the database outside the form: 503, the bucket is not asked', async () => {
    const { service, storage } = setup({ caseAdmin: true, refs: { upload_loadfile_original_open: () => ({ success: true, data: [[{ msg: 1,
      nOriginalid: ORIG, cKey: 'doc/case1/secret.pdf', cName: 'Index.csv', cType: 'csv', nBytes: 5 }]] }) } });
    await expect(service.download(q(), caller, false)).rejects.toMatchObject({ status: 503 });
    expect(storage.open).not.toHaveBeenCalled();
  });
});
