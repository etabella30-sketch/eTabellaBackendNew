/**
 * BT-6 (big tests 2026-12-18): the server's own size limits for chunked uploads. Until now only the page refused a file
 * over 20 GB; a signed-in caller sending to the server directly could send parts of any size and number and fill the disk.
 *
 * Settings (whole numbers of bytes, all optional; an invalid value is ignored and the default used):
 *  - UPLOAD_MAX_FILE_BYTES  largest file that is joined (default 20 GB, the page's own limit)
 *  - UPLOAD_MAX_PART_BYTES  largest part (default 16 MB: twice the page's 8 MB parts)
 *  - UPLOAD_MAX_PARTS       most parts of one file (default: the parts of a file of UPLOAD_MAX_FILE_BYTES at 8 MB)
 *  - UPLOAD_MIN_FREE_BYTES  free disk space that uploads never use (default 10 GB; 0 turns the check off)
 */
import { statfs } from 'fs/promises';

export const MIB = 1024 * 1024;
export const GIB = 1024 * MIB;
/** The page's part size for files of 16 MB and more (UPLOAD_TUNING.largeChunkBytes). */
export const PAGE_PART_BYTES = 8 * MIB;
export const DEFAULT_MAX_FILE_BYTES = 20 * GIB;
export const DEFAULT_MAX_PART_BYTES = 2 * PAGE_PART_BYTES;
export const DEFAULT_MIN_FREE_BYTES = 10 * GIB;

export interface UploadSizeLimits {
    readonly maxFileBytes: number;
    readonly maxPartBytes: number;
    readonly maxParts: number;
    readonly minFreeBytes: number;
}

export type SettingReader = (key: string) => unknown;

function wholeSetting(get: SettingReader, key: string, min: number): number | undefined {
    const raw = get(key);
    if (raw === undefined || raw === null) return undefined;
    const text = String(raw).trim();
    if (!/^\d+$/.test(text)) return undefined;
    const value = Number(text);
    return Number.isSafeInteger(value) && value >= min ? value : undefined;
}

export function readUploadSizeLimits(get: SettingReader): UploadSizeLimits {
    const maxFileBytes = wholeSetting(get, 'UPLOAD_MAX_FILE_BYTES', 1) ?? DEFAULT_MAX_FILE_BYTES;
    return {
        maxFileBytes,
        maxPartBytes: wholeSetting(get, 'UPLOAD_MAX_PART_BYTES', 1) ?? DEFAULT_MAX_PART_BYTES,
        maxParts: wholeSetting(get, 'UPLOAD_MAX_PARTS', 1) ?? Math.max(1, Math.ceil(maxFileBytes / PAGE_PART_BYTES)),
        minFreeBytes: wholeSetting(get, 'UPLOAD_MIN_FREE_BYTES', 0) ?? DEFAULT_MIN_FREE_BYTES,
    };
}

/**
 * multer limits of POST upload/upload-chunk only (the module's other file routes keep their own). Read at each request,
 * so the setting applies however the environment was loaded. fileSize is one byte over the limit because busboy marks a
 * file of exactly fileSize bytes as cut off; the service refuses anything over the limit itself.
 */
export function chunkPartMulterLimits(get: SettingReader = key => process.env[key]): { readonly fileSize: number } {
    return {
        get fileSize(): number {
            return readUploadSizeLimits(get).maxPartBytes + 1;
        },
    };
}

/** A limit the way the page says it: "20 GB", "16 MB", "1,500 bytes". */
export function formatLimit(bytes: number): string {
    if (bytes >= GIB && bytes % GIB === 0) return `${bytes / GIB} GB`;
    if (bytes >= MIB && bytes % MIB === 0) return `${bytes / MIB} MB`;
    return `${bytes.toLocaleString('en-US')} bytes`;
}

export const sizeWords = {
    file: (limits: UploadSizeLimits) => `Larger than the ${formatLimit(limits.maxFileBytes)} limit set by your administrator.`,
    parts: (limits: UploadSizeLimits) => `This file has more parts than the ${formatLimit(limits.maxFileBytes)} limit allows.`,
    part: (limits: UploadSizeLimits) => `A part of this file is larger than ${formatLimit(limits.maxPartBytes)}.`,
    disk: 'The server is short of disk space. Try again later.',
};

export type FreeBytesReader = (dir: string) => Promise<number>;

/** Free bytes an unprivileged process may use on the disk holding `dir`. */
export const statfsFreeBytes: FreeBytesReader = async dir => {
    const stats = await statfs(dir);
    return Number(stats.bavail) * Number(stats.bsize);
};

/**
 * Does the disk have room? Reads the free space at most once per `everyMs` (every part asks). When it cannot be read,
 * uploads go on (the old behaviour) and `onError` is told, at most once per interval.
 */
export class DiskSpaceGuard {
    private last?: { at: number; free: number };

    constructor(
        private readonly freeBytes: FreeBytesReader = statfsFreeBytes,
        private readonly now: () => number = Date.now,
        private readonly everyMs = 5_000,
        private readonly onError?: (error: unknown) => void,
    ) { }

    async hasRoom(dir: string, keepFree: number, more = 0): Promise<boolean> {
        if (keepFree <= 0 && more <= 0) return true;
        return (await this.free(dir)) >= keepFree + more;
    }

    private async free(dir: string): Promise<number> {
        const at = this.now();
        if (this.last && at - this.last.at < this.everyMs) return this.last.free;
        try {
            this.last = { at, free: await this.freeBytes(dir) };
        } catch (error) {
            this.last = { at, free: Number.POSITIVE_INFINITY };
            this.onError?.(error);
        }
        return this.last.free;
    }
}
