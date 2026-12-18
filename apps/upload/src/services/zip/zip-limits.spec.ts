import { randomBytes } from 'crypto';
import { Readable, Writable } from 'stream';
import { pipeline } from 'stream/promises';
import * as zlib from 'zlib';
import {
    checkEntryHeader, crc32, crc32Js, EntryLimiter, isNestedZip, readZipLimits, unsafeEntryPath,
    ZIP_LIMIT_DEFAULTS, ZipEntryRejected, ZipLimits, ZipStopped,
} from './zip-limits';

const GIB = 1024 ** 3;
const config = (env: Record<string, string>) => ({ get: (key: string) => env[key] });
const limits = (over: Partial<ZipLimits> = {}): ZipLimits => ({ ...ZIP_LIMIT_DEFAULTS, ...over });

/** Streams the packed bytes through the limiter as an entry is read: inflate (counted) -> check -> disk. */
async function unpack(limiter: EntryLimiter, packed: Buffer, deflated: boolean): Promise<Buffer> {
    const out: Buffer[] = [];
    const sink = new Writable({ write(chunk, _e, cb) { out.push(chunk); cb(); } });
    const stages: any[] = deflated
        ? [Readable.from([packed]), limiter.inflater(), limiter.check()]
        : [Readable.from([packed]), limiter.check()];
    await pipeline(stages[0], ...stages.slice(1), sink);
    return Buffer.concat(out);
}

describe('ZIP limits: configuration', () => {
    it('uses the owner\'s defaults when nothing is set', () => {
        expect(readZipLimits(config({}))).toEqual({
            maxEntries: 200_000, maxTotalBytes: 60 * GIB, maxRatio: 100, ratioGraceBytes: 1024 * 1024, verifyCrc: true,
        });
    });

    it('reads every limit from the environment', () => {
        expect(readZipLimits(config({
            ZIP_MAX_ENTRIES: '10', ZIP_MAX_TOTAL_BYTES: '5000', ZIP_MAX_RATIO: '20', ZIP_RATIO_GRACE_BYTES: '0', ZIP_VERIFY_CRC: 'false',
        }))).toEqual({ maxEntries: 10, maxTotalBytes: 5000, maxRatio: 20, ratioGraceBytes: 0, verifyCrc: false });
    });

    it.each([['abc'], ['-5'], ['0'], ['NaN'], ['Infinity']])('ignores an unusable limit %j and keeps the default', (bad) => {
        const read = readZipLimits(config({ ZIP_MAX_ENTRIES: bad, ZIP_MAX_TOTAL_BYTES: bad, ZIP_MAX_RATIO: bad }));
        expect(read.maxEntries).toBe(200_000);
        expect(read.maxTotalBytes).toBe(60 * GIB);
        expect(read.maxRatio).toBe(100);
    });

    it('works with a missing config service', () => {
        expect(readZipLimits(undefined)).toEqual(ZIP_LIMIT_DEFAULTS);
    });
});

describe('ZIP limits: entry names', () => {
    it.each([
        '../evil.pdf', 'a/../../evil.pdf', 'a/..', '..\\evil.pdf', 'a\\..\\..\\evil.pdf',
        '/etc/passwd', '\\abs.pdf', '//server/share/x.pdf', '\\\\server\\share\\x.pdf',
        'C:/Windows/x.pdf', 'c:x.pdf', 'C:\\x.pdf', 'a\u0000b.pdf', 'a\nb.pdf', '',
    ])('refuses the unsafe name %j', (name) => {
        expect(unsafeEntryPath(name)).toBe(true);
    });

    it.each([
        'Report.pdf', 'folder/Report.pdf', 'folder\\Report.pdf', 'a..b.pdf', '..foo/x.pdf', 'x/...pdf',
        'Annex 4 (final) – signed.pdf', 'dossier/été/É.pdf',
    ])('accepts the ordinary name %j', (name) => {
        expect(unsafeEntryPath(name)).toBe(false);
    });

    it('knows a ZIP inside the ZIP by its extension', () => {
        expect(isNestedZip('a/b/inner.ZIP')).toBe(true);
        expect(isNestedZip('a/zip/inner.pdf')).toBe(false);
        expect(isNestedZip('inner.zip.pdf')).toBe(false);
    });
});

describe('ZIP limits: table-of-contents check of one entry', () => {
    const entry = (over: any = {}) => ({ generalPurposeBitFlag: 0, compressionMethod: 8, compressedSize: 1000, uncompressedSize: 5000, ...over });

    it('passes an ordinary entry', () => {
        expect(checkEntryHeader(entry(), limits())).toBeNull();
        expect(checkEntryHeader(entry({ compressionMethod: 0, compressedSize: 10, uncompressedSize: 10 }), limits())).toBeNull();
    });

    it('fails a password-protected entry', () => {
        expect(checkEntryHeader(entry({ generalPurposeBitFlag: 0x1 }), limits())).toMatchObject({ code: 'ENTRY_ENCRYPTED' });
        // WinZip AES: method 99 with the encrypted flag is reported as password-protected, not as an unknown method
        expect(checkEntryHeader(entry({ generalPurposeBitFlag: 0x1, compressionMethod: 99 }), limits())).toMatchObject({ code: 'ENTRY_ENCRYPTED' });
    });

    it('fails an entry packed with a method that cannot be read', () => {
        expect(checkEntryHeader(entry({ compressionMethod: 12 }), limits())).toMatchObject({ code: 'ENTRY_UNSUPPORTED' });
    });

    it('fails a stored entry whose two sizes disagree as damaged', () => {
        expect(checkEntryHeader(entry({ compressionMethod: 0, compressedSize: 10, uncompressedSize: 99 }), limits()))
            .toMatchObject({ code: 'ENTRY_CORRUPTED' });
    });

    it('fails an entry that says it expands more than the ratio, once it is past the grace size', () => {
        const strict = limits({ maxRatio: 100, ratioGraceBytes: 0 });
        expect(checkEntryHeader(entry({ compressedSize: 10, uncompressedSize: 1000 }), strict)).toBeNull();
        expect(checkEntryHeader(entry({ compressedSize: 10, uncompressedSize: 1001 }), strict)).toMatchObject({ code: 'ENTRY_TOO_COMPRESSED' });
        expect(checkEntryHeader(entry({ compressedSize: 0, uncompressedSize: 101 }), strict)).toMatchObject({ code: 'ENTRY_TOO_COMPRESSED' });
        // under the grace size a very compressible small file (a blank page, a padded text) is not a bomb
        expect(checkEntryHeader(entry({ compressedSize: 10, uncompressedSize: 50_000 }), limits({ ratioGraceBytes: 64 * 1024 }))).toBeNull();
    });

    it('returns a ZipEntryRejected with a plain-language message', () => {
        const failure = checkEntryHeader(entry({ generalPurposeBitFlag: 0x1 }), limits());
        expect(failure).toBeInstanceOf(ZipEntryRejected);
        expect(failure.message).toMatch(/password-protected/);
    });
});

describe('ZIP limits: checking the bytes actually unpacked', () => {
    const zeros = Buffer.alloc(2 * 1024 * 1024);
    const packedZeros = zlib.deflateRawSync(zeros);

    it('lets an honest entry through unchanged and counts its bytes', async () => {
        const data = Buffer.from(randomBytes(6000).toString('base64'));
        const packed = zlib.deflateRawSync(data);
        const budget = { used: 0, max: 10 * 1024 * 1024 };
        const limiter = new EntryLimiter({ compressionMethod: 8, compressedSize: packed.length, uncompressedSize: data.length, crc32: crc32(data) },
            limits({ ratioGraceBytes: 0 }), budget);
        await expect(unpack(limiter, packed, true)).resolves.toEqual(data);
        expect(limiter.unpackedOut).toBe(data.length);
        expect(budget.used).toBe(data.length);
    });

    it('stops a bomb as soon as its real ratio passes the limit, even when the ZIP claims a harmless size', async () => {
        // the header claims 2 MB from 2 MB packed (ratio 1); the real packed data is ~2 KB, followed by
        // bytes the inflater never reads (a lying packed size), which must not count as packed input
        const budget = { used: 0, max: 10 * GIB };
        const limiter = new EntryLimiter({ compressionMethod: 8, compressedSize: zeros.length, uncompressedSize: zeros.length, crc32: crc32(zeros) },
            limits({ maxRatio: 100, ratioGraceBytes: 64 * 1024 }), budget);
        const error = await unpack(limiter, Buffer.concat([packedZeros, Buffer.alloc(zeros.length, 9)]), true).catch(e => e);
        expect(error).toBeInstanceOf(ZipEntryRejected);
        expect(error.code).toBe('ENTRY_TOO_COMPRESSED');
        expect(limiter.unpackedOut).toBeLessThan(zeros.length);
        expect(limiter.unpackedOut).toBeLessThanOrEqual(100 * limiter.packedIn + 64 * 1024);
    });

    it('fails an entry that unpacks to more than its header says, without writing past it', async () => {
        const limiter = new EntryLimiter({ compressionMethod: 8, compressedSize: packedZeros.length, uncompressedSize: 1000, crc32: 0 },
            limits({ maxRatio: 100_000 }), { used: 0, max: 10 * GIB });
        const error = await unpack(limiter, packedZeros, true).catch(e => e);
        expect(error).toMatchObject({ code: 'ENTRY_CORRUPTED' });
        expect(limiter.unpackedOut).toBeLessThanOrEqual(1000);
    });

    it('fails an entry that unpacks to less than its header says', async () => {
        const data = Buffer.from('short');
        const limiter = new EntryLimiter({ compressionMethod: 0, compressedSize: 999, uncompressedSize: 999, crc32: crc32(data) },
            limits(), { used: 0, max: GIB });
        await expect(unpack(limiter, data, false)).rejects.toMatchObject({ code: 'ENTRY_CORRUPTED' });
    });

    it('fails an entry whose checksum does not match, and skips the check when it is switched off', async () => {
        const data = Buffer.from('checked text');
        const header = { compressionMethod: 0, compressedSize: data.length, uncompressedSize: data.length, crc32: (crc32(data) ^ 1) >>> 0 };
        await expect(unpack(new EntryLimiter(header, limits(), { used: 0, max: GIB }), data, false))
            .rejects.toMatchObject({ code: 'ENTRY_CORRUPTED', message: expect.stringMatching(/checksum/) });
        await expect(unpack(new EntryLimiter(header, limits({ verifyCrc: false }), { used: 0, max: GIB }), data, false))
            .resolves.toEqual(data);
    });

    it('stops the whole ZIP when the bytes written across entries pass the total limit', async () => {
        const data = Buffer.alloc(3000, 65);
        const budget = { used: 9000, max: 10_000 };
        const limiter = new EntryLimiter({ compressionMethod: 0, compressedSize: data.length, uncompressedSize: data.length, crc32: crc32(data) },
            limits(), budget);
        const error = await unpack(limiter, data, false).catch(e => e);
        expect(error).toBeInstanceOf(ZipStopped);
        expect(error.code).toBe('ZIP_TOO_LARGE');
        expect(budget.used).toBeLessThanOrEqual(10_000);
    });

    it('gives back the budget of an entry that is not kept', async () => {
        const data = Buffer.alloc(500, 66);
        const budget = { used: 100, max: GIB };
        const limiter = new EntryLimiter({ compressionMethod: 0, compressedSize: 500, uncompressedSize: 500, crc32: crc32(data) }, limits(), budget);
        await unpack(limiter, data, false);
        expect(budget.used).toBe(600);
        limiter.release();
        expect(budget.used).toBe(100);
    });

    it('a stored entry never fails the ratio check', async () => {
        const data = Buffer.alloc(200_000);
        const limiter = new EntryLimiter({ compressionMethod: 0, compressedSize: data.length, uncompressedSize: data.length, crc32: crc32(data) },
            limits({ maxRatio: 2, ratioGraceBytes: 0 }), { used: 0, max: GIB });
        await expect(unpack(limiter, data, false)).resolves.toHaveLength(200_000);
    });
});

describe('ZIP limits: CRC-32', () => {
    it('the built-in and the fallback agree, also when fed in pieces', () => {
        const data = Buffer.from('The quick brown fox jumps over the lazy dog');
        expect(crc32(data)).toBe(0x414fa339);
        expect(crc32Js(data)).toBe(0x414fa339);
        expect(crc32Js(data.subarray(10), crc32Js(data.subarray(0, 10)))).toBe(0x414fa339);
        expect(crc32(data.subarray(10), crc32(data.subarray(0, 10)))).toBe(0x414fa339);
    });
});
