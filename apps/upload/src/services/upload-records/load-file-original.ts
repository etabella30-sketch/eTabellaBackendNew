import { PayloadTooLargeException } from '@nestjs/common';
import { createHash, randomUUID } from 'crypto';
import type { Request } from 'express';
import type { StorageEngine } from 'multer';
import * as yauzl from 'yauzl';

/**
 * Original load file (owner decision D1, 2026-12-18; migration 18a): the pieces that touch neither the database nor
 * the bucket. The original Excel / CSV a person gave an upload is kept, for audit and troubleshooting, at
 *   cases/<nCaseid>/uploads/<nUPid>/load-file/<random uuid v4>.<xlsx|csv>
 * The uuid is random, so a key cannot be guessed from the case, the batch or the file name (the bucket answers anyone
 * who knows a key: owner 2026-12-18, bucket and policy unchanged). The key never leaves the server.
 */

/** Largest original kept (the database's limit too). */
export const LOAD_FILE_ORIGINAL_MAX_BYTES = 25 * 1024 * 1024;
/** The form field of the file. */
export const LOAD_FILE_ORIGINAL_FIELD = 'file';

export type OriginalType = 'xlsx' | 'csv';

export const ORIGINAL_CONTENT_TYPES: Record<OriginalType, string> = {
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  csv: 'text/csv',
};

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const UUID_V4 = '[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';
/** Every key this feature writes or reads (the database checks the same form, with the case and batch). */
export const LOAD_FILE_ORIGINAL_KEY_RE = new RegExp(
  `^cases/[0-9a-f-]{36}/uploads/[0-9a-f-]{36}/load-file/${UUID_V4}\\.(xlsx|csv)$`);
// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;
/** Most entries an .xlsx may list before it is refused unread (a workbook has a few dozen). */
const XLSX_MAX_ENTRIES = 10000;

/** The bucket key of a new original. Ids must be uuids (nothing unchecked from a request reaches the key). */
export function loadFileOriginalKey(nCaseid: string, nUPid: string, type: OriginalType, id: string = randomUUID()): string {
  if (!UUID_RE.test(nCaseid) || !UUID_RE.test(nUPid) || !UUID_RE.test(id) || !(type === 'xlsx' || type === 'csv')) {
    throw new Error('Invalid original load file key parts.');
  }
  return `cases/${nCaseid.toLowerCase()}/uploads/${nUPid.toLowerCase()}/load-file/${id.toLowerCase()}.${type}`;
}

/**
 * The file name as the person had it, with its type from the extension; null when it is not a plain .xlsx / .csv name
 * (a folder in it, a control character, longer than 260 characters, nothing before the extension).
 */
export function cleanOriginalName(value: unknown): { cName: string; cType: OriginalType } | null {
  if (typeof value !== 'string') return null;
  const cName = value.trim();
  if (!cName || cName.length > 260 || /[/\\]/.test(cName) || CONTROL.test(cName)) return null;
  const match = /^(.+)\.(xlsx|csv)$/i.exec(cName);
  if (!match || !match[1].trim()) return null;
  return { cName, cType: match[2].toLowerCase() as OriginalType };
}

/** The extension of a name that is not .xlsx / .csv (for the 415 answer), or null. */
export function otherExtension(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const match = /\.([A-Za-z0-9]{1,10})$/.exec(value.trim());
  return match && !/^(xlsx|csv)$/i.test(match[1]) ? match[1].toLowerCase() : null;
}

/**
 * null when the bytes are what the extension says; else the refusal (the route answers 415 / 400):
 *  - .xlsx: a ZIP (PK\x03\x04) whose directory lists [Content_Types].xml and the xl/ workbook parts, without macros;
 *  - .csv: text (UTF-8 or a single-byte code page): no NUL and no control characters but tab, line feed, return.
 */
export async function checkOriginalContent(buffer: Buffer, type: OriginalType): Promise<string | null> {
  if (!buffer?.length) return 'The original load file is empty.';
  if (type === 'csv') {
    for (const byte of buffer) {
      if (byte < 0x20 && byte !== 0x09 && byte !== 0x0a && byte !== 0x0d) return 'This file is not a text (CSV) file.';
    }
    return null;
  }
  const notWorkbook = 'This file is not an Excel workbook (.xlsx).';
  if (buffer.length < 30 || buffer.readUInt32LE(0) !== 0x04034b50) return notWorkbook;
  let names: string[];
  try {
    names = await zipNames(buffer);
  } catch {
    return notWorkbook;
  }
  if (!names.includes('[content_types].xml') || !names.some((n) => n.startsWith('xl/'))) return notWorkbook;
  if (names.some((n) => n.startsWith('xl/') && n.endsWith('vbaproject.bin'))) return 'A workbook with macros cannot be kept.';
  return null;
}

/** The entry names of a ZIP held in memory, lower case with "/" (its central directory only; nothing is unpacked). */
function zipNames(buffer: Buffer): Promise<string[]> {
  return new Promise((resolve, reject) => {
    yauzl.fromBuffer(buffer, { lazyEntries: true, autoClose: true, decodeStrings: true, strictFileNames: false, validateEntrySizes: true },
      (err, zip) => {
        if (err || !zip) return reject(err ?? new Error('no zip'));
        if (zip.entryCount > XLSX_MAX_ENTRIES) {
          zip.close();
          return reject(new Error('too many entries'));
        }
        const names: string[] = [];
        zip.on('entry', (entry: yauzl.Entry) => {
          names.push(String(entry.fileName).replace(/\\/g, '/').toLowerCase());
          zip.readEntry();
        });
        zip.on('end', () => resolve(names));
        zip.on('error', reject);
        zip.readEntry();
      });
  });
}

/**
 * Content-Disposition of a download: attachment, the name in plain ASCII (anything else, quotes and back slashes as
 * "_") and in full as UTF-8 (RFC 5987). Control characters never reach the header.
 */
export function originalContentDisposition(name: string): string {
  // eslint-disable-next-line no-control-regex
  const safe = String(name ?? '').replace(/[\u0000-\u001f\u007f]/g, '_').trim() || 'load-file';
  const ascii = safe.replace(/[^\x20-\x7e]/g, '_').replace(/["\\]/g, '_');
  const encoded = encodeURIComponent(safe).replace(/['()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  return `attachment; filename="${ascii}"; filename*=UTF-8''${encoded}`;
}

/** What the storage below leaves on the multer file. */
export interface HashedFile {
  buffer: Buffer;
  size: number;
  sha256: string;
}

/**
 * Multer storage for the original: kept in memory (never on disk), its SHA-256 computed while it streams in. More
 * than maxBytes is refused with 413 (multer's own fileSize limit normally stops it first).
 */
export function hashingMemoryStorage(maxBytes: number = LOAD_FILE_ORIGINAL_MAX_BYTES): StorageEngine {
  return {
    _handleFile(_req: Request, file: Express.Multer.File, cb: (error?: any, info?: Partial<Express.Multer.File>) => void): void {
      const hash = createHash('sha256');
      const parts: Buffer[] = [];
      let size = 0;
      let finished = false;
      const finish = (error: unknown, info?: HashedFile) => {
        if (finished) return;
        finished = true;
        if (error) cb(error);
        else cb(null, info as unknown as Partial<Express.Multer.File>);
      };
      file.stream.on('data', (chunk: Buffer) => {
        if (finished) return;
        size += chunk.length;
        if (size > maxBytes) {
          parts.length = 0;
          finish(new PayloadTooLargeException('The original load file is larger than 25 MB.'));
          file.stream.resume();
          return;
        }
        hash.update(chunk);
        parts.push(chunk);
      });
      file.stream.on('error', (error: unknown) => finish(error));
      file.stream.on('end', () => finish(null, { buffer: Buffer.concat(parts, size), size, sha256: hash.digest('hex') }));
    },
    _removeFile(_req: Request, file: Express.Multer.File & { buffer?: Buffer }, cb: (error: Error | null) => void): void {
      delete file.buffer;
      cb(null);
    },
  };
}

/**
 * FileInterceptor options of POST upload/load-file-original: one file of at most 25 MB, a few small fields, memory.
 * fileSize is one byte over the limit because busboy marks a file of exactly fileSize bytes as cut off; the storage
 * above refuses anything over LOAD_FILE_ORIGINAL_MAX_BYTES itself.
 */
export function loadFileOriginalMulterOptions() {
  return {
    storage: hashingMemoryStorage(),
    limits: { fileSize: LOAD_FILE_ORIGINAL_MAX_BYTES + 1, files: 1, fields: 4, fieldSize: 1024, fieldNameSize: 32, parts: 6, headerPairs: 20 },
  };
}
