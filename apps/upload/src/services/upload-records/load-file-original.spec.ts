/**
 * Original load file (owner decision D1, 2026-12-18; migration 18a): the pieces with no database or bucket.
 *  - the bucket key: cases/<case>/uploads/<batch>/load-file/<random uuid v4>.<xlsx|csv> (unguessable, never a name);
 *  - the file name the person had: kept as written, refused with a folder, a control character or a wrong extension;
 *  - the content must be what the extension says: an .xlsx is a ZIP holding a workbook (no macros), a .csv is text;
 *  - the download header names the file without letting the name break out of it;
 *  - multer storage that keeps the file in memory and computes its SHA-256 while it streams (25 MB at most).
 */
import { createHash } from 'crypto';
import { PassThrough } from 'stream';
import * as ExcelJS from 'exceljs';
// eslint-disable-next-line @typescript-eslint/no-var-requires
const archiver = require('archiver');
import {
  LOAD_FILE_ORIGINAL_MAX_BYTES, checkOriginalContent, cleanOriginalName, hashingMemoryStorage, loadFileOriginalKey,
  loadFileOriginalMulterOptions, originalContentDisposition,
} from './load-file-original';

const CASE = '22222222-2222-4222-8222-222222222222';
const UP = '44444444-4444-4444-8444-444444444444';
const UUID_V4 = '[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';

async function xlsx(): Promise<Buffer> {
  const book = new ExcelJS.Workbook();
  const sheet = book.addWorksheet('Index');
  sheet.addRow(['Path', 'Tab']);
  sheet.addRow(['Vol 1/a.pdf', '1']);
  return Buffer.from(await book.xlsx.writeBuffer());
}

async function zip(entries: Record<string, string>): Promise<Buffer> {
  const out = new PassThrough();
  const parts: Buffer[] = [];
  out.on('data', (c: Buffer) => parts.push(c));
  const done = new Promise<void>((resolve) => out.on('end', () => resolve()));
  const a = archiver('zip');
  a.pipe(out);
  for (const [name, text] of Object.entries(entries)) a.append(text, { name });
  await a.finalize();
  await done;
  return Buffer.concat(parts);
}

describe('original load file: bucket key', () => {
  it('is cases/<case>/uploads/<batch>/load-file/<random uuid v4>.<type>, lower case', () => {
    const key = loadFileOriginalKey(CASE.toUpperCase(), UP, 'xlsx');
    expect(key).toMatch(new RegExp(`^cases/${CASE}/uploads/${UP}/load-file/${UUID_V4}\\.xlsx$`));
    expect(loadFileOriginalKey(CASE, UP, 'csv')).toMatch(new RegExp(`^cases/${CASE}/uploads/${UP}/load-file/${UUID_V4}\\.csv$`));
  });

  it('is random: two keys for the same batch differ, and never carry the file name', () => {
    const keys = new Set(Array.from({ length: 200 }, () => loadFileOriginalKey(CASE, UP, 'xlsx')));
    expect(keys.size).toBe(200);
    for (const k of keys) expect(k).not.toMatch(/index/i);
  });

  it('refuses ids that are not uuids (nothing from a request reaches the key unchecked)', () => {
    expect(() => loadFileOriginalKey('../x', UP, 'xlsx')).toThrow();
    expect(() => loadFileOriginalKey(CASE, 'a/b', 'xlsx')).toThrow();
    expect(() => loadFileOriginalKey(CASE, UP, 'pdf' as any)).toThrow();
  });
});

describe('original load file: name', () => {
  it.each([
    ['Index.xlsx', 'Index.xlsx', 'xlsx'],
    ['  Load File 2026.CSV ', 'Load File 2026.CSV', 'csv'],
    ['Pièces – index.xlsx', 'Pièces – index.xlsx', 'xlsx'],
  ])('%j is kept as %j (%s)', (input, cName, cType) => {
    expect(cleanOriginalName(input)).toEqual({ cName, cType });
  });

  it.each([
    ['../../etc/passwd.xlsx'], ['folder/Index.xlsx'], ['folder\\Index.xlsx'], ['Index\r\nX-Evil: 1.xlsx'], ['Ind\u0000ex.xlsx'],
    ['Index.xls'], ['Index.xlsm'], ['Index.pdf'], ['Index'], ['.xlsx'], [''], [`${'a'.repeat(256)}.xlsx`], [null], [42],
  ])('%j is refused', (input) => {
    expect(cleanOriginalName(input)).toBeNull();
  });
});

describe('original load file: content matches the extension', () => {
  it('a real .xlsx workbook passes', async () => {
    await expect(checkOriginalContent(await xlsx(), 'xlsx')).resolves.toBeNull();
  });

  it('a ZIP that is not a workbook (a Word file renamed .xlsx) is refused', async () => {
    const docx = await zip({ '[Content_Types].xml': '<Types/>', 'word/document.xml': '<w:document/>' });
    await expect(checkOriginalContent(docx, 'xlsx')).resolves.toMatch(/not an Excel workbook/i);
  });

  it('a workbook with macros (xl/vbaProject.bin) is refused', async () => {
    const xlsm = await zip({ '[Content_Types].xml': '<Types/>', 'xl/workbook.xml': '<workbook/>', 'xl/vbaProject.bin': 'MACRO' });
    await expect(checkOriginalContent(xlsm, 'xlsx')).resolves.toMatch(/macros/i);
  });

  it.each([
    ['a PDF renamed .xlsx', Buffer.from('%PDF-1.7\n%âã\n1 0 obj\n')],
    ['text renamed .xlsx', Buffer.from('Path,Tab\nVol 1/a.pdf,1\n')],
    ['a broken ZIP (signature only)', Buffer.concat([Buffer.from([0x50, 0x4b, 0x03, 0x04]), Buffer.alloc(40, 1)])],
    ['an old .xls (OLE) renamed .xlsx', Buffer.from([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1, 0, 0, 0, 0])],
  ])('%s is refused', async (_what, bytes) => {
    await expect(checkOriginalContent(bytes, 'xlsx')).resolves.toMatch(/not an Excel workbook/i);
  });

  it.each([
    ['UTF-8', Buffer.from('Path,Tab,Description\r\nVol 1/a.pdf,1,"Pièce, première"\r\n', 'utf8')],
    ['UTF-8 with BOM', Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from('Path;Tab\nx.pdf;1\n')])],
    ['windows-1252', Buffer.from([0x50, 0x61, 0x74, 0x68, 0x2c, 0x54, 0x61, 0x62, 0x0a, 0x50, 0xe8, 0x63, 0x65, 0x2c, 0x31, 0x0a])],
    ['tab separated', Buffer.from('Path\tTab\nx.pdf\t1\n')],
  ])('a %s .csv passes', async (_what, bytes) => {
    await expect(checkOriginalContent(bytes, 'csv')).resolves.toBeNull();
  });

  it('an .xlsx renamed .csv is refused', async () => {
    await expect(checkOriginalContent(await xlsx(), 'csv')).resolves.toMatch(/not a text \(CSV\) file/i);
  });

  it.each([
    ['a NUL byte', Buffer.from('Path,Tab\n\u0000x.pdf,1\n')],
    ['UTF-16 text (NUL bytes)', Buffer.from('﻿Path,Tab\n', 'utf16le')],
    ['binary control bytes', Buffer.from([0x50, 0x61, 0x01, 0x02, 0x1b, 0x0a])],
    ['a PDF renamed .csv', Buffer.concat([Buffer.from('%PDF-1.7\n'), Buffer.from([0x00, 0x01, 0x02, 0x03])])],
  ])('a .csv with %s is refused', async (_what, bytes) => {
    await expect(checkOriginalContent(bytes, 'csv')).resolves.toMatch(/not a text \(CSV\) file/i);
  });

  it('an empty file is refused', async () => {
    await expect(checkOriginalContent(Buffer.alloc(0), 'csv')).resolves.toMatch(/empty/i);
    await expect(checkOriginalContent(Buffer.alloc(0), 'xlsx')).resolves.toMatch(/empty/i);
  });
});

describe('original load file: download header', () => {
  it('names the file as an attachment, ASCII and UTF-8 forms', () => {
    expect(originalContentDisposition('Index.xlsx')).toBe(`attachment; filename="Index.xlsx"; filename*=UTF-8''Index.xlsx`);
    expect(originalContentDisposition('Pièces (1).csv'))
      .toBe(`attachment; filename="Pi_ces (1).csv"; filename*=UTF-8''Pi%C3%A8ces%20%281%29.csv`);
  });

  it('a name can never break out of the header (quotes, back slashes, line breaks, controls)', () => {
    const value = originalContentDisposition('a"b\\c\r\nSet-Cookie: x=1\u0000.csv');
    expect(value).not.toMatch(/[\r\n\u0000]/);
    expect(value.split('filename="')[1].split('"')[0]).toBe('a_b_c__Set-Cookie: x=1_.csv');
  });

  it('an empty or odd name still gives a usable one', () => {
    expect(originalContentDisposition('')).toBe(`attachment; filename="load-file"; filename*=UTF-8''load-file`);
  });
});

describe('original load file: multer storage (memory, SHA-256 while streaming)', () => {
  function handle(chunks: Buffer[], maxBytes?: number): Promise<{ err: any; info: any }> {
    const storage = hashingMemoryStorage(maxBytes);
    const stream = new PassThrough();
    const result = new Promise<{ err: any; info: any }>((resolve) =>
      storage._handleFile({} as any, { stream } as any, (err: any, info: any) => resolve({ err, info })));
    for (const c of chunks) stream.write(c);
    stream.end();
    return result;
  }

  it('keeps the bytes and their size and SHA-256', async () => {
    const parts = [Buffer.from('Path,Tab\n'), Buffer.from('a.pdf,1\n'), Buffer.alloc(70000, 0x41)];
    const all = Buffer.concat(parts);
    const { err, info } = await handle(parts);
    expect(err).toBeFalsy();
    expect(info.size).toBe(all.length);
    expect(info.buffer.equals(all)).toBe(true);
    expect(info.sha256).toBe(createHash('sha256').update(all).digest('hex'));
  });

  it('refuses more than the limit with 413 and keeps nothing', async () => {
    const { err, info } = await handle([Buffer.alloc(600, 1), Buffer.alloc(600, 2)], 1000);
    expect(err?.getStatus?.()).toBe(413);
    expect(info).toBeUndefined();
  });

  it('_removeFile drops the bytes', (done) => {
    const file: any = { buffer: Buffer.from('x') };
    hashingMemoryStorage()._removeFile({} as any, file, () => {
      expect(file.buffer).toBeUndefined();
      done();
    });
  });

  it('the route takes one file of at most 25 MB, few small fields, never the disk', () => {
    const o = loadFileOriginalMulterOptions();
    expect(LOAD_FILE_ORIGINAL_MAX_BYTES).toBe(25 * 1024 * 1024);
    // busboy marks a file of exactly fileSize bytes as cut off: one byte over, the storage refuses the rest (413)
    expect(o.limits).toMatchObject({ fileSize: LOAD_FILE_ORIGINAL_MAX_BYTES + 1, files: 1 });
    expect(o.limits.fields).toBeLessThanOrEqual(5);
    expect(o.limits.fieldSize).toBeLessThanOrEqual(2048);
    expect((o as any).dest).toBeUndefined();
    expect(typeof o.storage._handleFile).toBe('function');
  });
});
