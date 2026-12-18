import { Transform, TransformCallback } from 'stream';
import * as zlib from 'zlib';

/**
 * ZIP safeguards of the upload redesign (PLAN section 8, owner decision D6). Every limit has the
 * owner's default and can be changed with an environment variable. The limits are checked twice:
 * from the ZIP's table of contents before anything is unpacked, and again on the bytes actually
 * written while unpacking, because the sizes a ZIP states can lie.
 */
export interface ZipLimits {
    /** Entries in the ZIP's table of contents, folder entries included. */
    maxEntries: number;
    /** Bytes all the files of one ZIP may unpack to together. */
    maxTotalBytes: number;
    /** Unpacked bytes per packed byte, per entry. */
    maxRatio: number;
    /**
     * Unpacked size up to which an entry's ratio is not checked: a small, very compressible file
     * (a blank page, a padded text) is not a bomb. Not in the owner's table; set to 0 to always check.
     */
    ratioGraceBytes: number;
    /** Compare each unpacked entry's CRC-32 with the one the ZIP states (damaged data). */
    verifyCrc: boolean;
}

const KIB = 1024;
const MIB = 1024 * KIB;
const GIB = 1024 * MIB;

export const ZIP_LIMIT_DEFAULTS: Readonly<ZipLimits> = Object.freeze({
    maxEntries: 200_000,
    maxTotalBytes: 60 * GIB,
    maxRatio: 100,
    ratioGraceBytes: 1 * MIB,
    verifyCrc: true,
});

export const ZIP_LIMIT_ENV = Object.freeze({
    maxEntries: 'ZIP_MAX_ENTRIES',
    maxTotalBytes: 'ZIP_MAX_TOTAL_BYTES',
    maxRatio: 'ZIP_MAX_RATIO',
    ratioGraceBytes: 'ZIP_RATIO_GRACE_BYTES',
    verifyCrc: 'ZIP_VERIFY_CRC',
});

function numberFrom(value: unknown, fallback: number, allowZero = false): number {
    if (value === undefined || value === null || value === '') return fallback;
    const n = Number(value);
    return Number.isFinite(n) && (n > 0 || (allowZero && n === 0)) ? n : fallback;
}

function flagFrom(value: unknown, fallback: boolean): boolean {
    if (value === undefined || value === null || value === '') return fallback;
    if (typeof value === 'boolean') return value;
    return !/^(false|0|no|off)$/i.test(String(value).trim());
}

/** The limits in force, read from the app's configuration (environment). */
export function readZipLimits(config: { get(key: string): unknown } | undefined | null): ZipLimits {
    const get = (key: string) => config?.get?.(key);
    return {
        maxEntries: Math.floor(numberFrom(get(ZIP_LIMIT_ENV.maxEntries), ZIP_LIMIT_DEFAULTS.maxEntries)),
        maxTotalBytes: numberFrom(get(ZIP_LIMIT_ENV.maxTotalBytes), ZIP_LIMIT_DEFAULTS.maxTotalBytes),
        maxRatio: numberFrom(get(ZIP_LIMIT_ENV.maxRatio), ZIP_LIMIT_DEFAULTS.maxRatio),
        ratioGraceBytes: numberFrom(get(ZIP_LIMIT_ENV.ratioGraceBytes), ZIP_LIMIT_DEFAULTS.ratioGraceBytes, true),
        verifyCrc: flagFrom(get(ZIP_LIMIT_ENV.verifyCrc), ZIP_LIMIT_DEFAULTS.verifyCrc),
    };
}

/** Why one entry was not unpacked. The other entries of the ZIP carry on. */
export type ZipEntryFailureCode =
    | 'ENTRY_UNSAFE_PATH'
    | 'ENTRY_ENCRYPTED'
    | 'ENTRY_UNSUPPORTED'
    | 'ENTRY_TOO_COMPRESSED'
    | 'ENTRY_CORRUPTED';

/** Why unpacking of the whole ZIP stopped. Entries already saved stay. */
export type ZipStopCode = 'ZIP_TOO_MANY_ENTRIES' | 'ZIP_TOO_LARGE' | 'ZIP_NOTHING_TO_UNPACK';

export interface ZipEntryFailure {
    path: string;
    code: ZipEntryFailureCode;
    message: string;
}

/** One entry is refused for good (a retry would refuse it again); the rest of the ZIP continues. */
export class ZipEntryRejected extends Error {
    constructor(readonly code: ZipEntryFailureCode, message: string) {
        super(message);
        this.name = 'ZipEntryRejected';
    }
}

/** The whole ZIP is over a limit: unpacking stops for good; entries already saved stay. */
export class ZipStopped extends Error {
    constructor(readonly code: ZipStopCode, message: string) {
        super(message);
        this.name = 'ZipStopped';
    }
}

export const isZipEntryRejected = (error: unknown): error is ZipEntryRejected =>
    error instanceof ZipEntryRejected || (error as any)?.name === 'ZipEntryRejected';

export const isZipStopped = (error: unknown): error is ZipStopped =>
    error instanceof ZipStopped || (error as any)?.name === 'ZipStopped';

/** "60 GB", "1.5 MB": binary units, as Windows shows sizes. */
export function formatBytes(bytes: number): string {
    const units: [number, string][] = [[GIB, 'GB'], [MIB, 'MB'], [KIB, 'KB']];
    for (const [size, unit] of units) {
        if (bytes >= size) {
            const value = bytes / size;
            return `${Number.isInteger(value) ? value : value.toFixed(1)} ${unit}`;
        }
    }
    return `${bytes} bytes`;
}

export const formatCount = (n: number): string => n.toLocaleString('en-GB');

export const entryFailures = {
    unsafePath: () => new ZipEntryRejected('ENTRY_UNSAFE_PATH',
        'Not unpacked: its name points outside the ZIP (a ".." part, an absolute path or a drive letter).'),
    encrypted: () => new ZipEntryRejected('ENTRY_ENCRYPTED', 'Not unpacked: the file is password-protected.'),
    unsupported: (method: number) => new ZipEntryRejected('ENTRY_UNSUPPORTED',
        `Not unpacked: the file is packed with a method eTabella cannot read (method ${method}).`),
    tooCompressed: (limits: ZipLimits) => new ZipEntryRejected('ENTRY_TOO_COMPRESSED',
        `Not unpacked: the file expands more than ${formatCount(limits.maxRatio)} times its packed size, as ZIP bombs do.`),
    corrupted: (detail: string) => new ZipEntryRejected('ENTRY_CORRUPTED', `Not unpacked: the file is damaged inside the ZIP (${detail}).`),
};

export const zipStops = {
    tooManyEntries: (count: number, limits: ZipLimits) => new ZipStopped('ZIP_TOO_MANY_ENTRIES',
        `This ZIP has ${formatCount(count)} entries; the limit is ${formatCount(limits.maxEntries)} per ZIP. Nothing was unpacked.`),
    tooLargeDeclared: (total: number, limits: ZipLimits) => new ZipStopped('ZIP_TOO_LARGE',
        `This ZIP would unpack to ${formatBytes(total)}; the limit is ${formatBytes(limits.maxTotalBytes)} per ZIP. Nothing was unpacked.`),
    tooLargeWritten: (limits: ZipLimits) => new ZipStopped('ZIP_TOO_LARGE',
        `Unpacking stopped: the files in this ZIP unpack to more than ${formatBytes(limits.maxTotalBytes)}, the limit per ZIP.`),
    nothingToUnpack: (refused: number) => new ZipStopped('ZIP_NOTHING_TO_UNPACK',
        `None of the ${formatCount(refused)} files in this ZIP could be unpacked; the reason for each is listed.`),
};

// eslint-disable-next-line no-control-regex
const CONTROL_CHARS = /[\u0000-\u001f\u007f]/;

/**
 * True when an entry's name could leave the ZIP's own folders, or cannot be stored as a name:
 * a ".." part, an absolute path (also "\\server\share"), a drive letter, or a control character.
 * A backslash counts as a folder separator, as yauzl and Windows tools treat it ("a\b.pdf" is
 * "a/b.pdf"), so "..\x" is refused as "../x" is.
 */
export function unsafeEntryPath(name: string): boolean {
    if (typeof name !== 'string' || !name || CONTROL_CHARS.test(name)) return true;
    const normal = name.replace(/\\/g, '/');
    if (normal.startsWith('/') || /^[A-Za-z]:/.test(normal)) return true;
    return normal.split('/').includes('..');
}

/** A ZIP inside the ZIP: kept as a document, never unpacked. */
export const isNestedZip = (name: string): boolean => /\.zip$/i.test(String(name ?? ''));

/** The fields of a yauzl entry the checks use. */
export interface ZipEntryHeader {
    generalPurposeBitFlag?: number;
    compressionMethod: number;
    compressedSize: number;
    uncompressedSize: number;
    crc32?: number;
}

/** True when `unpacked` bytes from `packed` bytes passes the ratio (above the grace size). */
export function exceedsRatio(unpacked: number, packed: number, limits: ZipLimits): boolean {
    return unpacked > limits.ratioGraceBytes && unpacked > limits.maxRatio * Math.max(packed, 1);
}

/** The table-of-contents check of one file entry: the reason it cannot be unpacked, or null. */
export function checkEntryHeader(entry: ZipEntryHeader, limits: ZipLimits): ZipEntryRejected | null {
    if ((entry.generalPurposeBitFlag ?? 0) & 0x1) return entryFailures.encrypted();
    if (entry.compressionMethod !== 0 && entry.compressionMethod !== 8) return entryFailures.unsupported(entry.compressionMethod);
    if (entry.compressionMethod === 0 && entry.compressedSize !== entry.uncompressedSize) {
        return entryFailures.corrupted('its two sizes in the table of contents disagree');
    }
    if (exceedsRatio(entry.uncompressedSize, entry.compressedSize, limits)) return entryFailures.tooCompressed(limits);
    return null;
}

/** Bytes written by all the entries of one ZIP so far, against the total limit. */
export interface ZipBudget {
    used: number;
    max: number;
}

let crcTable: Uint32Array | undefined;

/** CRC-32 (the ZIP checksum) in plain JavaScript, for a Node without zlib.crc32. */
export function crc32Js(data: Uint8Array, previous = 0): number {
    if (!crcTable) {
        crcTable = new Uint32Array(256);
        for (let n = 0; n < 256; n++) {
            let c = n;
            for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
            crcTable[n] = c >>> 0;
        }
    }
    let crc = (previous ^ 0xffffffff) >>> 0;
    for (let i = 0; i < data.length; i++) crc = crcTable[(crc ^ data[i]) & 0xff] ^ (crc >>> 8);
    return (crc ^ 0xffffffff) >>> 0;
}

const nativeCrc32: ((data: Uint8Array, value?: number) => number) | undefined = (zlib as any).crc32;

/** CRC-32, by zlib when this Node has it (v20.15+ / v22.2+). */
export function crc32(data: Uint8Array, previous = 0): number {
    return nativeCrc32 ? nativeCrc32(data, previous) >>> 0 : crc32Js(data, previous);
}

/**
 * Watches one entry while it is unpacked. `inflater()` (deflated entries) counts the packed bytes
 * zlib really consumed; `check()` sits just before the disk and refuses each chunk that would make
 * the entry bigger than its header says, pass the ratio, or pass the ZIP's total limit. At the end
 * it checks the size and the CRC-32. Nothing past a limit is ever written.
 */
export class EntryLimiter {
    unpackedOut = 0;
    private inflate: zlib.InflateRaw | null = null;
    private crc = 0;

    constructor(private readonly entry: ZipEntryHeader, private readonly limits: ZipLimits, private readonly budget: ZipBudget) {}

    /** Packed bytes read so far: what zlib consumed (a stored entry is its own packed size). */
    get packedIn(): number {
        return this.inflate ? this.inflate.bytesWritten : this.unpackedOut;
    }

    inflater(): zlib.InflateRaw {
        this.inflate = zlib.createInflateRaw();
        return this.inflate;
    }

    check(): Transform {
        return new Transform({
            transform: (chunk: Buffer, _encoding: BufferEncoding, done: TransformCallback) => {
                const out = this.unpackedOut + chunk.length;
                if (out > this.entry.uncompressedSize) return done(entryFailures.corrupted('it unpacks to more than the ZIP says'));
                if (this.inflate && exceedsRatio(out, this.packedIn, this.limits)) return done(entryFailures.tooCompressed(this.limits));
                if (this.budget.used + chunk.length > this.budget.max) return done(zipStops.tooLargeWritten(this.limits));
                this.budget.used += chunk.length;
                this.unpackedOut = out;
                if (this.limits.verifyCrc) this.crc = crc32(chunk, this.crc);
                done(null, chunk);
            },
            flush: (done: TransformCallback) => {
                if (this.unpackedOut !== this.entry.uncompressedSize) return done(entryFailures.corrupted('it unpacks to less than the ZIP says'));
                if (this.limits.verifyCrc && this.crc !== ((this.entry.crc32 ?? 0) >>> 0)) {
                    return done(entryFailures.corrupted('its checksum does not match'));
                }
                done();
            },
        });
    }

    /** Gives back to the ZIP's total the bytes of an entry that is not kept. */
    release(): void {
        this.budget.used -= this.unpackedOut;
        this.unpackedOut = 0;
    }
}
