import * as crypto from 'crypto';
import * as fs from 'fs';
import * as path from 'path';
import * as zlib from 'zlib';
import { ZipService } from './zip.service';
import { buildZip, FixtureEntry, makeAssets, removeAssets } from './zip-fixture-spec';
import { ZipStopped } from './zip-limits';

// ZIP safeguards (upload redesign PLAN section 8, decision D6), run end to end through the real
// ZipService with real ZIP files: yauzl reads them, entries are written to a temp assets folder,
// and only storage (MovingToS3) and the database are stand-ins.

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ZIP_PATH = `doc/case${CASE}/file_1.zip`;

describe('ZIP safeguards (real ZIP files)', () => {
    let assets: string;
    let svc: ZipService;
    let mover: { MovingToS3: jest.Mock };
    let fileInfo: { finalUpdate: jest.Mock; jobFailed: jest.Mock };
    let stored: Record<string, Buffer>;
    let detail: any;

    function create(env: Record<string, string> = {}) {
        const config = { get: (key: string) => (key === 'ASSETS' ? assets : env[key]) };
        const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
        stored = {};
        mover = { MovingToS3: jest.fn(async (_detail: any, _type: string, item: any, fpath: string) => {
            stored[item.path] = fs.readFileSync(fpath);
            return true;
        }) };
        fileInfo = { finalUpdate: jest.fn(async () => ({ msg: 1 })), jobFailed: jest.fn(async () => ({ msg: 1 })) };
        svc = new ZipService(config as any, {} as any, fileInfo as any, { emit: jest.fn() } as any, logs as any,
            {} as any, {} as any, {} as any, {} as any, mover as any);
    }

    /** Opens and reads the ZIP's table of contents, as the unzip job does. */
    async function read(entries: FixtureEntry[]) {
        fs.writeFileSync(path.join(assets, ZIP_PATH), buildZip(entries));
        await expect(svc.openZipFile(ZIP_PATH)).resolves.toBe(true);
        svc.files = await svc.readFiles();
        return svc.files;
    }

    /** What et_upload_unzip_extractation returns: one row per file, saved as doc/case<id>/dc_<n>.<ext>. */
    function rowsFor(result: any[]) {
        return result.filter(r => !r.isFolder).map((r, i) => ({ nBundledetailid: `doc-${i + 1}`, path: r.path, name: r.name,
            cSavepath: `doc/case${CASE}/dc_${i + 1}.${String(r.name).split('.').pop().toLowerCase()}` }));
    }

    /** Reads, builds the folder plan and unpacks every row, as the unzip job does. */
    async function unpack(entries: FixtureEntry[]) {
        await read(entries);
        await svc.formateData(svc.files);
        const rows = rowsFor(svc.result);
        const outcome = await svc.extrationIndividual(detail, rows).then(v => v, e => e);
        try { svc.zipFile.close(); } catch (_) { /* closed */ }
        return { rows, outcome };
    }

    const extracted = () => fs.readdirSync(path.join(assets, 'doc', `case${CASE}`)).filter(n => n.startsWith('dc_'));
    const random = (n: number) => crypto.randomBytes(n);

    beforeEach(() => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        assets = makeAssets(CASE);
        detail = { nJobid: 'job-1', nUPid: 'upload-1', identifier: 'zip-1', converttype: 'N', nUserid: 'owner' };
        create();
    });

    afterEach(() => {
        try { svc?.zipFile?.close(); } catch (_) { /* closed */ }
        svc?.clearLogAction();
        removeAssets(assets);
        jest.restoreAllMocks();
    });

    it('unpacks an ordinary ZIP exactly as before: same folder plan, same bytes, nothing failed', async () => {
        const a = random(5000);
        const b = Buffer.from('docx bytes '.repeat(50));
        const c = Buffer.from('plain text');
        const { rows, outcome } = await unpack([
            { name: 'Bundle/' }, { name: 'Bundle/A.pdf', data: a, method: 0 },
            { name: 'Bundle/Sub/B.docx', data: b }, { name: 'C.txt', data: c },
        ]);
        expect(outcome).toBe(true);
        // the folder plan sent to the database (characterisation of formateData)
        expect(svc.result.map(r => [r.ids, r.name, r.isFolder, r.parentId && svc.result.find(p => p.id === r.parentId).name, r.path])).toEqual([
            [1, 'Bundle', true, null, 'Bundle/A.pdf'],
            [2, 'A.pdf', false, 'Bundle', 'Bundle/A.pdf'],
            [3, 'Sub', true, 'Bundle', 'Bundle/Sub/B.docx'],
            [4, 'B.docx', false, 'Sub', 'Bundle/Sub/B.docx'],
            [5, 'C.txt', false, null, 'C.txt'],
        ]);
        expect(stored).toEqual({ 'Bundle/A.pdf': a, 'Bundle/Sub/B.docx': b, 'C.txt': c });
        expect(mover.MovingToS3.mock.calls.map(call => call[1])).toEqual(['N', 'N', 'N']);
        expect(svc.failures).toEqual([]);
        expect(rows.every((r: any) => r._zipComplete)).toBe(true);
    });

    it('builds the folder plan of a large ZIP quickly (no scan of everything read so far per entry)', async () => {
        const many = Array.from({ length: 50_000 }, (_, i) => ({ path: `f${i % 500}/g${i % 7}/file${i}.pdf`, entry: { i } }));
        const started = Date.now();
        await svc.formateData(many);
        svc.files = many;
        for (const item of many.slice(-5000)) expect(await svc.findEntry(item.path.toUpperCase())).toBe(item.entry);
        expect(Date.now() - started).toBeLessThan(5000);
        expect(svc.result.filter(r => !r.isFolder)).toHaveLength(50_000);
    }, 60_000);

    it('stops before reading entries when the ZIP has more entries than allowed (folders count)', async () => {
        create({ ZIP_MAX_ENTRIES: '3' });
        const error = await read([{ name: 'A/' }, { name: 'A/1.pdf', data: 'x' }, { name: 'A/2.pdf', data: 'y' }, { name: '3.pdf', data: 'z' }]).catch(e => e);
        expect(error).toBeInstanceOf(ZipStopped);
        expect(error.code).toBe('ZIP_TOO_MANY_ENTRIES');
        expect(error.message).toMatch(/4 entries.*limit is 3/);
        expect(extracted()).toEqual([]);
    });

    it('stops before unpacking when the table of contents says the ZIP unpacks to more than the total limit', async () => {
        create({ ZIP_MAX_TOTAL_BYTES: '1000' });
        const error = await read([{ name: 'a.pdf', data: random(600), method: 0 }, { name: 'b.pdf', data: random(600), method: 0 }]).catch(e => e);
        expect(error).toMatchObject({ code: 'ZIP_TOO_LARGE' });
        expect(error.message).toMatch(/Nothing was unpacked/);
        expect(extracted()).toEqual([]);
    });

    it('fails a ZIP-bomb entry found in the table of contents; the other entries are unpacked', async () => {
        create({ ZIP_MAX_RATIO: '10', ZIP_RATIO_GRACE_BYTES: '1024' });
        const ok = random(4000);
        const { outcome } = await unpack([{ name: 'bomb.txt', data: Buffer.alloc(200_000) }, { name: 'ok.pdf', data: ok }]);
        expect(outcome).toBe(true);
        expect(svc.files.map(f => f.path)).toEqual(['ok.pdf']);
        expect(stored).toEqual({ 'ok.pdf': ok });
        expect(svc.failures).toEqual([{ path: 'bomb.txt', code: 'ENTRY_TOO_COMPRESSED', message: expect.stringMatching(/10 times/) }]);
    });

    it('stops a ZIP-bomb entry while unpacking when its header lies about the sizes; nothing of it is left on disk', async () => {
        create({ ZIP_MAX_RATIO: '10', ZIP_RATIO_GRACE_BYTES: '1024' });
        const ok = random(3000);
        const zeros = Buffer.alloc(400_000);
        // claims 400 KB unpacked from 100 KB packed (ratio 4); the real packed data is ~400 bytes
        const { rows, outcome } = await unpack([
            { name: 'ok.pdf', data: ok, method: 0 },
            { name: 'bomb.txt', data: zeros, declaredPackedSize: 100_000 },
            { name: 'filler.bin', data: random(110_000), method: 0 },
        ]);
        expect(outcome).toBe(true);
        expect(svc.files.map(f => f.path)).toEqual(['ok.pdf', 'bomb.txt', 'filler.bin']);
        expect(Object.keys(stored).sort()).toEqual(['filler.bin', 'ok.pdf']);
        expect(svc.failures).toEqual([{ path: 'bomb.txt', code: 'ENTRY_TOO_COMPRESSED', message: expect.any(String) }]);
        const bombRow: any = rows.find(r => r.path === 'bomb.txt');
        expect(bombRow._zipFailed).toMatchObject({ code: 'ENTRY_TOO_COMPRESSED' });
        expect(bombRow._zipComplete).toBeUndefined();
        expect(fs.existsSync(path.join(assets, bombRow.cSavepath))).toBe(false);
    });

    it('stops unpacking when the bytes really written pass the total limit; entries already saved stay', async () => {
        // the table of contents is not trusted: the limit is enforced again on the bytes written
        const entries: FixtureEntry[] = Array.from({ length: 8 }, (_, i) => ({ name: `e${i}.txt`, data: Buffer.alloc(4096, 65 + i), method: 0 }));
        await read(entries);
        svc.limits.maxTotalBytes = 10_000;
        await svc.formateData(svc.files);
        const rows: any[] = rowsFor(svc.result);
        const outcome = await svc.extrationIndividual(detail, rows).then(v => v, e => e);
        expect(outcome).toBeInstanceOf(ZipStopped);
        expect(outcome.code).toBe('ZIP_TOO_LARGE');
        const saved = rows.filter(r => r._zipComplete);
        expect(saved.length).toBe(2);
        expect(Object.keys(stored).sort()).toEqual(saved.map(r => r.path).sort());
        for (const r of saved) expect(stored[r.path]).toEqual(Buffer.alloc(4096, 65 + Number(r.path.slice(1, 2))));
        // nothing of the stopped entries is left on disk; they are not reported as failed entries
        expect(extracted().length).toBe(2);
        expect(svc.failures).toEqual([]);
        expect(svc.progress()).toMatchObject({ total: 8, completed: 2, failed: 0 });
    });

    it('counts the bytes of entries saved by an earlier try, so a retry cannot unpack past the limit', async () => {
        create({ ZIP_MAX_TOTAL_BYTES: '10000' });
        const entries: FixtureEntry[] = Array.from({ length: 4 }, (_, i) => ({ name: `e${i}.bin`, data: random(4000), method: 0 }));
        fs.writeFileSync(path.join(assets, ZIP_PATH), buildZip(entries));
        // the table of contents says 16 KB, over the limit: the whole ZIP is refused before unpacking
        await svc.openZipFile(ZIP_PATH);
        await expect(svc.readFiles()).rejects.toMatchObject({ code: 'ZIP_TOO_LARGE' });
        svc.zipFile.close();
        // a retry that skips the table of contents check still counts what an earlier try saved
        create({ ZIP_MAX_TOTAL_BYTES: '10000' });
        await svc.openZipFile(ZIP_PATH);
        svc.files = await new Promise<any[]>((resolve) => {
            const files: any[] = [];
            svc.zipFile.on('entry', (entry: any) => { files.push({ path: String(entry.fileName), entry }); svc.zipFile.readEntry(); });
            svc.zipFile.on('end', () => resolve(files));
            svc.zipFile.readEntry();
        });
        await svc.formateData(svc.files);
        const rows: any[] = rowsFor(svc.result);
        rows[0]._zipComplete = true;
        rows[1]._zipComplete = true;
        const outcome = await svc.extrationIndividual(detail, rows).then(v => v, e => e);
        expect(outcome).toMatchObject({ code: 'ZIP_TOO_LARGE' });
        expect(Object.keys(stored)).toEqual([]);
    });

    it('keeps a ZIP inside the ZIP as a document: not unpacked, not converted', async () => {
        detail.converttype = 'C';
        detail.bIsocr = true;
        const inner = buildZip([{ name: 'deep.pdf', data: 'inner' }]);
        const { outcome } = await unpack([{ name: 'Inner.ZIP', data: inner }, { name: 'a.pdf', data: random(100) }]);
        expect(outcome).toBe(true);
        expect(stored['Inner.ZIP']).toEqual(inner);
        const nested = mover.MovingToS3.mock.calls.find(call => call[2].path === 'Inner.ZIP');
        expect(nested[1]).toBe('N');
        expect(nested[0].bIsocr).toBe(false);
        expect(mover.MovingToS3.mock.calls.filter(call => call[2].path === 'Inner.ZIP')).toHaveLength(1);
        expect(svc.files.map(f => f.path)).not.toContain('deep.pdf');
    });

    it('fails a password-protected entry; the rest continues', async () => {
        const ok = random(500);
        const { outcome } = await unpack([{ name: 'secret.pdf', data: random(500), encrypted: true, method: 0 }, { name: 'ok.pdf', data: ok }]);
        expect(outcome).toBe(true);
        expect(stored).toEqual({ 'ok.pdf': ok });
        expect(svc.failures).toEqual([{ path: 'secret.pdf', code: 'ENTRY_ENCRYPTED', message: expect.stringMatching(/password-protected/) }]);
    });

    it.each([
        ['damaged data', { packed: Buffer.from([0xff, 0xfe, 0xfd, 0xfc, 0x00, 0x13, 0x37]) }],
        ['a wrong checksum', { crc: 12345 }],
        ['a header that says it is smaller', { declaredSize: 10 }],
        ['a header that says it is bigger', { declaredSize: 99_999 }],
    ])('reports an entry with %s as damaged; the rest continues and the job is not failed', async (_label, damage) => {
        const ok = random(700);
        const { rows, outcome } = await unpack([{ name: 'bad.txt', data: Buffer.from('some text '.repeat(100)), ...damage }, { name: 'ok.pdf', data: ok }]);
        expect(outcome).toBe(true);
        expect(stored).toEqual({ 'ok.pdf': ok });
        expect(svc.failures).toEqual([{ path: 'bad.txt', code: 'ENTRY_CORRUPTED', message: expect.stringMatching(/damaged/) }]);
        expect(fs.existsSync(path.join(assets, (rows.find((r: any) => r.path === 'bad.txt') as any).cSavepath))).toBe(false);
        expect(fileInfo.jobFailed).not.toHaveBeenCalled();
    });

    it('reports a stored entry whose two sizes disagree as damaged, without failing the whole ZIP', async () => {
        const ok = random(300);
        const { outcome } = await unpack([{ name: 'bad.pdf', data: random(300), method: 0, declaredSize: 299 }, { name: 'ok.pdf', data: ok }]);
        expect(outcome).toBe(true);
        expect(stored).toEqual({ 'ok.pdf': ok });
        expect(svc.failures).toEqual([{ path: 'bad.pdf', code: 'ENTRY_CORRUPTED', message: expect.any(String) }]);
    });

    it('reports an entry packed with an unknown method; the rest continues', async () => {
        const ok = random(300);
        const { outcome } = await unpack([{ name: 'lzma.pdf', data: random(300), method: 14 }, { name: 'ok.pdf', data: ok }]);
        expect(outcome).toBe(true);
        expect(svc.failures).toEqual([{ path: 'lzma.pdf', code: 'ENTRY_UNSUPPORTED', message: expect.stringMatching(/method 14/) }]);
    });

    it.each([
        '../evil.pdf', 'docs/../../evil.pdf', '/etc/evil.pdf', 'C:/evil.pdf', 'C:\\Windows\\evil.pdf', '..\\..\\evil.pdf', '\\\\server\\share\\evil.pdf',
    ])('rejects the entry %j (it would leave the ZIP\'s folders) instead of failing the whole ZIP', async (name) => {
        const ok = random(200);
        const { outcome } = await unpack([{ name, data: 'evil' }, { name: 'docs/ok.pdf', data: ok }]);
        expect(outcome).toBe(true);
        expect(stored).toEqual({ 'docs/ok.pdf': ok });
        expect(svc.result.map(r => r.name)).toEqual(['docs', 'ok.pdf']);
        expect(svc.failures).toEqual([{ path: name.replace(/\\/g, '/'), code: 'ENTRY_UNSAFE_PATH', message: expect.any(String) }]);
    });

    it('still treats a backslash as a folder separator, as Windows tools write it (no traversal)', async () => {
        const ok = random(200);
        const { outcome } = await unpack([{ name: 'Bundle\\Sub\\ok.pdf', data: ok }]);
        expect(outcome).toBe(true);
        expect(stored).toEqual({ 'Bundle/Sub/ok.pdf': ok });
        expect(svc.result.filter(r => r.isFolder).map(r => r.name)).toEqual(['Bundle', 'Sub']);
    });

    it('does not send failed entries to the final status update, where they would be marked complete', async () => {
        const ok = random(400);
        await unpack([{ name: 'bad.txt', data: 'text', crc: 1 }, { name: 'ok.pdf', data: ok }]);
        await svc.saveFinal('job-1', detail, true);
        const sent = JSON.parse(fileInfo.finalUpdate.mock.calls[0][0].jFiles);
        expect(sent.map((f: any) => f.nBundledetailid)).toEqual(['doc-2']);
        expect(fileInfo.finalUpdate.mock.calls[0][0].cIsFinal).toBe('Y');
    });

    it('reports every failure with its reason in the final ZIP-REPORT', async () => {
        const emit = jest.fn();
        (svc as any).utility = { emit };
        await unpack([{ name: '../x.pdf', data: 'x' }, { name: 'bad.txt', data: 'text', crc: 1 }, { name: 'ok.pdf', data: random(10) }]);
        svc.sendReport(detail, true);
        expect(emit).toHaveBeenLastCalledWith({ event: 'ZIP-REPORT', data: expect.objectContaining({
            totalTasks: 3, completedTasks: 1, failedTasks: 2,
            failures: [expect.objectContaining({ path: '../x.pdf', code: 'ENTRY_UNSAFE_PATH' }), expect.objectContaining({ path: 'bad.txt', code: 'ENTRY_CORRUPTED' })],
        }) });
    });

    it('keeps inflate output streaming (a large honest entry is unpacked intact)', async () => {
        const big = Buffer.concat([random(300_000), zlib.deflateRawSync(random(1000))]);
        const { outcome } = await unpack([{ name: 'big.pdf', data: big }]);
        expect(outcome).toBe(true);
        expect(stored['big.pdf'].equals(big)).toBe(true);
    });
});
