/**
 * Upload redesign Phase 1, item 4: the parts of an upload are the files on disk in its chunk folder, each named by its
 * number (a part still arriving has a temporary `<n>.<random>.part` name and is not counted). A file is joined once,
 * after its last part arrived, and only when every part is there and they add up to the size the upload announced.
 * G1: a part may arrive with its SHA-256; it is checked on arrival and kept beside the part as `<n>.sha256`, and the
 * join checks the part against it again. D2: an unfinished upload's parts are kept 7 days after its last activity.
 */
import { Dirent, Stats, createReadStream, promises as fsPromises } from 'fs';
import { createHash, randomBytes } from 'crypto';
import * as path from 'path';
import { isArrivingPartName } from './upload-paths';

/** A whole part: its number, without leading zeros (how the upload service names it). */
const PART_NAME_RE = /^(0|[1-9]\d{0,8})$/;
/** G1: a part's checksum as the page sends it and as it is kept: SHA-256, 64 lower-case hex characters. */
const PART_CHECKSUM_RE = /^[0-9a-f]{64}$/;
/** `<n>.sha256`: the checksum part n arrived with, kept beside it. Never taken for a part (not all digits). */
const CHECKSUM_NAME_RE = /^(0|[1-9]\d{0,8})\.sha256$/;
/** `<n>.sha256.<random hex>.tmp`: a checksum being written (renamed to `<n>.sha256` once whole). */
const CHECKSUM_TEMP_RE = /^(0|[1-9]\d{0,8})\.sha256\.[0-9a-f]{1,32}\.tmp$/;

export const DAY_MS = 24 * 3600 * 1000;
/** D2: the parts of an unfinished upload are kept this many days after its last activity, unless set otherwise. */
export const DEFAULT_PARTS_RETENTION_DAYS = 7;
/** No upload has more parts than this (20 GB in 8 MB parts is 2,560); a larger number is refused as nonsense. */
export const MAX_PARTS = 10_000_000;
/** How many missing parts are named in an answer (all are counted). */
const MAX_NAMED_MISSING = 50;

export interface PartsCheck {
    ok: boolean;
    /** The number of parts the file has (0 when that number is not valid). */
    total: number;
    /** The bytes of parts 0 to total - 1 that are there. */
    bytes: number;
    /** The first missing part numbers, at most 50. */
    missing: number[];
    /** Why it may not be joined ('' when it may). */
    message: string;
}

/** The whole parts in `dir`, by number, with their sizes; empty when the folder does not exist. */
export async function listHeldParts(dir: string): Promise<Map<number, number>> {
    let entries: Dirent[];
    try {
        entries = await fsPromises.readdir(dir, { withFileTypes: true });
    } catch (error) {
        if (error?.code === 'ENOENT') return new Map();
        throw error;
    }
    const found: Array<[number, number]> = [];
    for (const entry of entries) {
        if (!entry.isFile() || !PART_NAME_RE.test(entry.name)) continue;
        try {
            found.push([Number(entry.name), (await fsPromises.stat(path.join(dir, entry.name))).size]);
        } catch (error) {
            if (error?.code !== 'ENOENT') throw error; // removed in the meantime: not held
        }
    }
    return new Map(found.sort((a, b) => a[0] - b[0]));
}

const absent = (value: unknown) => value === undefined || value === null || value === '';

/**
 * May the file be joined from `held`? It needs every part 0 to `totalChunks` - 1 and, when `filesize` is given, those
 * parts must add up to it. Without `totalChunks`, every part up to the last one held is needed. Parts beyond the
 * number are not joined and not counted.
 */
export function checkParts(held: Map<number, number>, totalChunks: unknown, filesize: unknown): PartsCheck {
    let total: number;
    if (absent(totalChunks)) {
        total = 0;
        for (const n of held.keys()) if (n + 1 > total) total = n + 1;
    } else {
        total = Number(totalChunks);
    }
    if (!Number.isInteger(total) || total < 1 || total > MAX_PARTS) {
        return { ok: false, total: 0, bytes: 0, missing: [], message: 'The number of parts of this file is not valid' };
    }
    let bytes = 0;
    let within = 0;
    for (const [n, size] of held) {
        if (n < total) {
            bytes += size;
            within++;
        }
    }
    if (within < total) {
        const missing: number[] = [];
        for (let n = 0; n < total && missing.length < MAX_NAMED_MISSING; n++) if (!held.has(n)) missing.push(n);
        return { ok: false, total, bytes, missing, message: `The server is missing ${total - within} of ${total} parts of this file` };
    }
    if (!absent(filesize)) {
        const size = Number(filesize);
        if (!Number.isSafeInteger(size) || size < 0) {
            return { ok: false, total, bytes, missing: [], message: 'The size of this file is not valid' };
        }
        if (bytes !== size) {
            return { ok: false, total, bytes, missing: [], message: `The parts of this file add up to ${bytes} bytes, not ${size}` };
        }
    }
    return { ok: true, total, bytes, missing: [], message: '' };
}

/** G1: true for a part checksum: SHA-256 as 64 lower-case hex characters (nothing else, not upper case). */
export function isPartChecksum(value: unknown): value is string {
    return typeof value === 'string' && PART_CHECKSUM_RE.test(value);
}

/** The SHA-256 of the file's bytes, as 64 lower-case hex characters (read as a stream: parts are megabytes). */
export function sha256OfFile(file: string): Promise<string> {
    return new Promise((resolve, reject) => {
        const hash = createHash('sha256');
        const stream = createReadStream(file);
        stream.on('error', reject);
        stream.on('data', (data) => hash.update(data));
        stream.on('end', () => resolve(hash.digest('hex')));
    });
}

const checksumFile = (dir: string, n: number) => path.join(dir, `${n}.sha256`);

/**
 * Keeps `checksum` as `<dir>/<n>.sha256`, whole or not at all: written and flushed under a temporary name, then renamed
 * over any earlier one. Nothing is written for a value that is not a checksum.
 */
export async function writePartChecksum(dir: string, n: number, checksum: string): Promise<void> {
    if (!isPartChecksum(checksum) || !Number.isSafeInteger(n) || n < 0) throw new Error('Not a part checksum');
    const temp = path.join(dir, `${n}.sha256.${randomBytes(6).toString('hex')}.tmp`);
    let handle: fsPromises.FileHandle | null = null;
    try {
        handle = await fsPromises.open(temp, 'wx');
        await handle.writeFile(checksum, 'utf8');
        await handle.sync();
        await handle.close();
        handle = null;
        await fsPromises.rename(temp, checksumFile(dir, n));
    } catch (error) {
        if (handle) await handle.close().catch(() => undefined);
        await fsPromises.unlink(temp).catch(() => undefined);
        throw error;
    }
}

/** The checksum part n arrived with; null when none was kept. Fails when what is kept is not a checksum. */
export async function readPartChecksum(dir: string, n: number): Promise<string | null> {
    let text: string;
    try {
        text = await fsPromises.readFile(checksumFile(dir, n), 'utf8');
    } catch (error) {
        if (error?.code === 'ENOENT') return null;
        throw error;
    }
    const value = text.trim();
    if (!isPartChecksum(value)) throw new Error(`The checksum kept for part ${n} is not valid`);
    return value;
}

/** Removes the checksum kept for part n (none kept is fine). */
export async function removePartChecksum(dir: string, n: number): Promise<void> {
    try {
        await fsPromises.unlink(checksumFile(dir, n));
    } catch (error) {
        if (error?.code !== 'ENOENT') throw error;
    }
}

/** What a file in a part folder is: a whole part, its checksum, a part still arriving, a checksum being written. */
export type PartFileKind = 'part' | 'checksum' | 'arriving' | 'checksum-temp';

export function partFileKind(name: string): PartFileKind | null {
    if (PART_NAME_RE.test(name)) return 'part';
    if (CHECKSUM_NAME_RE.test(name)) return 'checksum';
    if (isArrivingPartName(name)) return 'arriving';
    if (CHECKSUM_TEMP_RE.test(name)) return 'checksum-temp';
    return null;
}

/**
 * D2: the last activity of an upload, in ms: the newest whole part or kept checksum in its folder, or the folder's own
 * time when it holds none. A part still arriving or cut off does not count (it is not a part that arrived). Null when
 * the upload has no folder.
 */
export async function lastPartActivity(dir: string): Promise<number | null> {
    let folder: Stats;
    let entries: Dirent[];
    try {
        folder = await fsPromises.stat(dir);
        entries = await fsPromises.readdir(dir, { withFileTypes: true });
    } catch (error) {
        if (error?.code === 'ENOENT') return null;
        throw error;
    }
    let newest: number | null = null;
    for (const entry of entries) {
        const kind = entry.isFile() ? partFileKind(entry.name) : null;
        if (kind !== 'part' && kind !== 'checksum') continue;
        try {
            const { mtimeMs } = await fsPromises.stat(path.join(dir, entry.name));
            if (newest === null || mtimeMs > newest) newest = mtimeMs;
        } catch (error) {
            if (error?.code !== 'ENOENT') throw error; // removed in the meantime
        }
    }
    return newest ?? folder.mtimeMs;
}

/**
 * D2: days the parts of an unfinished upload are kept (UPLOAD_PARTS_RETENTION_DAYS). Unset, not a number, or less than
 * one day: 7, so a mistyped setting can never remove the parts of an upload that is still running.
 */
export function partsRetentionDays(raw: unknown): number {
    if (raw === undefined || raw === null || raw === '') return DEFAULT_PARTS_RETENTION_DAYS;
    const days = Number(raw);
    return Number.isFinite(days) && days >= 1 ? days : DEFAULT_PARTS_RETENTION_DAYS;
}
