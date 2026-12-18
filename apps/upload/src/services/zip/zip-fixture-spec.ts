import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import * as zlib from 'zlib';
import { crc32 } from './zip-limits';

/**
 * Test-only ZIP writer (the name ends in "-spec.ts" so the app build leaves it out, and it is not a
 * test itself). It writes the bytes by hand so a test can make what real tools refuse to make:
 * names with "..", absolute paths and drive letters, the encryption flag, lying sizes, wrong
 * checksums and damaged data.
 */
export interface FixtureEntry {
    /** The name exactly as stored in the ZIP. A name ending in "/" is a folder. */
    name: string;
    data?: Buffer | string;
    /** 0 = stored, 8 = deflated (default), anything else is written as given. */
    method?: number;
    /** Sets the "encrypted" flag (the data itself is not really encrypted). */
    encrypted?: boolean;
    /** The unpacked size written in both headers instead of the real one. */
    declaredSize?: number;
    /** The packed size written in both headers instead of the real one (it must stay inside the file). */
    declaredPackedSize?: number;
    /** The CRC-32 written in both headers instead of the real one. */
    crc?: number;
    /** The packed bytes written instead of the real ones (damaged data). */
    packed?: Buffer;
}

export function buildZip(entries: FixtureEntry[]): Buffer {
    const locals: Buffer[] = [];
    const centrals: Buffer[] = [];
    let offset = 0;
    for (const e of entries) {
        const name = Buffer.from(e.name, 'utf8');
        const data = Buffer.isBuffer(e.data) ? e.data : Buffer.from(e.data ?? '', 'utf8');
        const isFolder = e.name.endsWith('/');
        const method = isFolder ? 0 : e.method ?? 8;
        let packed = e.packed ?? (method === 8 ? zlib.deflateRawSync(data) : data);
        if (e.encrypted && !e.packed) packed = Buffer.concat([Buffer.alloc(12, 7), packed]);
        const crc = e.crc ?? crc32(data);
        const size = e.declaredSize ?? data.length;
        const packedSize = e.declaredPackedSize ?? packed.length;
        const flags = 0x800 | (e.encrypted ? 0x1 : 0);

        const local = Buffer.alloc(30);
        local.writeUInt32LE(0x04034b50, 0);
        local.writeUInt16LE(20, 4);
        local.writeUInt16LE(flags, 6);
        local.writeUInt16LE(method, 8);
        local.writeUInt16LE(0, 10);
        local.writeUInt16LE(0x21, 12);
        local.writeUInt32LE(crc >>> 0, 14);
        local.writeUInt32LE(packedSize, 18);
        local.writeUInt32LE(size, 22);
        local.writeUInt16LE(name.length, 26);
        local.writeUInt16LE(0, 28);
        locals.push(local, name, packed);

        const central = Buffer.alloc(46);
        central.writeUInt32LE(0x02014b50, 0);
        central.writeUInt16LE(20, 4);
        central.writeUInt16LE(20, 6);
        central.writeUInt16LE(flags, 8);
        central.writeUInt16LE(method, 10);
        central.writeUInt16LE(0, 12);
        central.writeUInt16LE(0x21, 14);
        central.writeUInt32LE(crc >>> 0, 16);
        central.writeUInt32LE(packedSize, 20);
        central.writeUInt32LE(size, 24);
        central.writeUInt16LE(name.length, 28);
        central.writeUInt16LE(0, 30);
        central.writeUInt16LE(0, 32);
        central.writeUInt16LE(0, 34);
        central.writeUInt16LE(0, 36);
        central.writeUInt32LE(isFolder ? 0x10 : 0, 38);
        central.writeUInt32LE(offset, 42);
        centrals.push(central, name);

        offset += local.length + name.length + packed.length;
    }
    const directory = Buffer.concat(centrals);
    const end = Buffer.alloc(22);
    end.writeUInt32LE(0x06054b50, 0);
    end.writeUInt16LE(0, 4);
    end.writeUInt16LE(0, 6);
    end.writeUInt16LE(entries.length, 8);
    end.writeUInt16LE(entries.length, 10);
    end.writeUInt32LE(directory.length, 12);
    end.writeUInt32LE(offset, 16);
    end.writeUInt16LE(0, 20);
    return Buffer.concat([...locals, directory, end]);
}

/** A fresh folder under the OS temp folder, with the `doc/case<id>/` folder extraction writes into. */
export function makeAssets(caseId: string): string {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'etab-zip-'));
    fs.mkdirSync(path.join(root, 'doc', `case${caseId}`), { recursive: true });
    return root + path.sep;
}

export function removeAssets(root: string): void {
    fs.rmSync(root, { recursive: true, force: true });
}
