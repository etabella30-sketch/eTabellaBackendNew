jest.mock('child_process', () => ({ exec: jest.fn() }));
jest.mock('fs/promises', () => ({ unlink: jest.fn(async () => undefined), stat: jest.fn(async () => ({ size: 1234 })) }));
import { exec } from 'child_process';
import * as fsp from 'fs/promises';
import { filecopyService } from './filecopy.service';

// Safe Replace (upload redesign Phase 1, P0-F1 / G7): a replacement is put in storage and its stored size compared
// with the file on disk BEFORE the document is switched to it. Then the copy job finishes the usual after-copy work
// (version, notification, local clean-up) without sending the file to storage a second time.

const DOC = '11111111-1111-4111-8111-111111111111';
const UPLOAD = '22222222-2222-4222-8222-222222222222';
const REL = 'doc/case55555555-5555-4555-8555-555555555555/file_123.PDF';
const config = { get: (key: string) => ({ S3_SYNC_PATH: '/fixtures/', S3_BUCKET_PATH: 's3://fixtures/', S3_EXC_PATH: 's3cmd' }[key]) };
const run = exec as unknown as jest.Mock;

function fixture() {
    const db = { rowQuery: jest.fn(async () => ({ success: true, data: [] })) };
    const logs = { info: jest.fn(), error: jest.fn() };
    const service = new filecopyService({} as never, config as never, logs as never, db as never, {} as never, {} as never, { emit: jest.fn() } as never);
    jest.spyOn(service, 'removeUpdateVersion').mockResolvedValue(undefined);
    return { service, logs };
}
const lsLine = (size: number, rel = REL) => `2026-12-17 05:00     ${size}   s3://fixtures/${rel}\n`;
const answer = (byCommand: (cmd: string) => [Error | null, string]) =>
    run.mockImplementation((cmd: string, callback: (e: Error | null, out: string, err: string) => void) => {
        const [error, out] = byCommand(cmd);
        callback(error, out, '');
    });

beforeEach(() => {
    jest.clearAllMocks();
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
});
afterEach(() => jest.restoreAllMocks());

describe('storeReplacement', () => {
    it('puts the file, then lists it, and says yes when the stored size equals the size on disk', async () => {
        const f = fixture();
        answer((cmd) => [null, cmd.includes(' ls ') ? lsLine(1234) : 'ok']);
        await expect(f.service.storeReplacement(REL)).resolves.toBe(true);
        const commands = run.mock.calls.map((c) => c[0] as string);
        expect(commands[0]).toBe(`s3cmd put '/fixtures/${REL}' 's3://fixtures/${REL}'`);
        expect(commands[1]).toBe(`s3cmd ls 's3://fixtures/${REL}'`);
        expect(fsp.stat).toHaveBeenCalledWith(`/fixtures/${REL}`);
    });

    it('says no when the stored size differs', async () => {
        const f = fixture();
        answer((cmd) => [null, cmd.includes(' ls ') ? lsLine(1000) : 'ok']);
        await expect(f.service.storeReplacement(REL)).resolves.toBe(false);
    });

    it('says no when the listing shows only another object that starts with the same name', async () => {
        const f = fixture();
        answer((cmd) => [null, cmd.includes(' ls ') ? lsLine(1234, `${REL}.bak`) : 'ok']);
        await expect(f.service.storeReplacement(REL)).resolves.toBe(false);
    });

    it('says no when the put fails, without listing', async () => {
        const f = fixture();
        answer((cmd) => [cmd.includes(' put ') ? new Error('storage unavailable') : null, '']);
        await expect(f.service.storeReplacement(REL)).resolves.toBe(false);
        expect(run).toHaveBeenCalledTimes(1);
    });

    it.each(["doc/case1/a'b.PDF", 'doc/case1/$(id).PDF', 'doc/case1/a;rm -rf x.PDF', 'doc/case1/a`b`.PDF', '../etc/passwd', ''])(
        'refuses an unsafe path %j without running anything', async (rel) => {
            const f = fixture();
            await expect(f.service.storeReplacement(rel)).resolves.toBe(false);
            expect(run).not.toHaveBeenCalled();
        });
});

describe('copyFile for a file that is already stored', () => {
    it('does not send it to storage again, but still records the version and cleans up the local copy', async () => {
        const f = fixture();
        answer(() => [null, 'ok']);
        await expect(f.service.copyFile(REL, undefined, null, DOC, null, null, null, UPLOAD, null, null, false, true)).resolves.toBe(true);
        expect(run).not.toHaveBeenCalled();
        expect(f.service.removeUpdateVersion).toHaveBeenCalledWith(DOC, REL, expect.any(String), null);
        expect(fsp.unlink).toHaveBeenCalledWith(`/fixtures/${REL}`);
    });

    it('without the flag it still sends the file to storage as before', async () => {
        const f = fixture();
        answer(() => [null, 'ok']);
        await f.service.copyFile(REL, undefined, null, DOC, null, null, null, UPLOAD);
        expect(run.mock.calls[0][0]).toBe(`s3cmd put /fixtures/${REL} s3://fixtures/${REL}`);
    });
});
