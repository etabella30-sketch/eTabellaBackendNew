/**
 * Upload redesign, owner decision D2 + safeguard G9: the cleaner of unfinished uploads' temporary parts.
 *  - Only under the chunk root, only real folders named like an upload identifier; links are never followed.
 *  - A part folder goes when its newest part / checksum (the folder's own time when it holds none) is older than the
 *    retention (UPLOAD_PARTS_RETENTION_DAYS, 7 by default), no complete-upload has claimed it (a join may be running)
 *    and no part is still arriving. A stray `<n>.<random>.part` older than a day goes on its own.
 *  - Never a document, never anything it does not recognise, never a database row. Every removal is logged.
 *  - Off unless UPLOAD_CLEANER_MODE is "on" AND UPLOAD_CLEANER_ENABLED is "true" (removing files on production waits for
 *    the owner's yes; D2 2026-12-18: modes in upload-cleaner.mode.spec.ts); hourly when on.
 * Each test runs in its own empty temp working directory (the chunk root is relative to it, as in production); the
 * clock is the `now` handed to sweep().
 */
import 'reflect-metadata';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { DbService } from '@app/global/db/pg/db.service';

import { UploadCleanerService } from './upload-cleaner.service';
import { UploadModule } from '../../upload.module';

const DAY = 24 * 3600 * 1000;
const NOW = Date.parse('2026-12-17T12:00:00Z');
const ROOT = 'assets/upload-chunks';
const A = 'file_1a2b3c.PDF_aaaaaaaa-0000-4000-8000-000000000001';
const B = 'Exhibit 7 (final).pdf_bbbbbbbb-0000-4000-8000-000000000002';
const C = 'cccccccc-0000-4000-8000-000000000003'; // venue identifier

const ago = (days: number) => new Date(NOW - days * DAY);
const age = (p: string, days: number) => fs.utimesSync(p, ago(days), ago(days));

/** A part folder whose files have the given ages (days); the folder's own time is set last. */
function folder(id: string, files: Record<string, number>, folderDays = 30): string {
  const dir = path.join(ROOT, id);
  fs.mkdirSync(dir, { recursive: true });
  for (const [name, days] of Object.entries(files)) {
    fs.writeFileSync(path.join(dir, name), `data of ${name}`);
    age(path.join(dir, name), days);
  }
  age(dir, folderDays);
  return dir;
}

function setup(env: Record<string, string> = {}, claims: string[] = []) {
  const redis = { keyExists: jest.fn(async (key: string) => (claims.includes(key) ? 1 : 0)) };
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const config = { get: (k: string) => env[k] };
  const cleaner = new UploadCleanerService(config as any, redis as any, logs as any);
  return { cleaner, redis, logs };
}

describe('upload cleaner (D2, G9)', () => {
  let home: string;
  let work: string;
  beforeAll(() => { home = process.cwd(); });
  beforeEach(() => {
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-cleaner-'));
    process.chdir(work);
  });
  afterEach(() => {
    jest.useRealTimers();
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  describe('which part folders go', () => {
    it('removes a folder whose newest part is older than 7 days and that no completion claims, with its checksums; logs it', async () => {
      const { cleaner, logs, redis } = setup();
      folder(A, { '0': 9, '1': 8, '0.sha256': 9, '1.sha256': 8 });
      const report = await cleaner.sweep(NOW);
      expect(fs.existsSync(path.join(ROOT, A))).toBe(false);
      expect(report.removedFolders).toEqual([A]);
      expect(redis.keyExists).toHaveBeenCalledWith(`upload-complete/${A}`);
      expect(logs.info).toHaveBeenCalledWith(expect.stringContaining(`removed the parts of unfinished upload ${A}`), 'upload/cleaner');
      expect(fs.existsSync(ROOT)).toBe(true); // the root itself stays
    });

    it('keeps a folder with a recent part, however old its other parts are (and does not ask Redis)', async () => {
      const { cleaner, redis } = setup();
      folder(A, { '0': 40, '1': 20, '2': 6.9 });
      const report = await cleaner.sweep(NOW);
      expect(fs.readdirSync(path.join(ROOT, A)).sort()).toEqual(['0', '1', '2']);
      expect(report.removedFolders).toEqual([]);
      expect(redis.keyExists).not.toHaveBeenCalled();
    });

    it('a recent checksum file counts as activity too', async () => {
      const { cleaner } = setup();
      folder(A, { '0': 10, '0.sha256': 1 });
      await cleaner.sweep(NOW);
      expect(fs.readdirSync(path.join(ROOT, A)).sort()).toEqual(['0', '0.sha256']);
    });

    it('keeps an expired folder that complete-upload has claimed (a join may be running)', async () => {
      const { cleaner } = setup({}, [`upload-complete/${A}`]);
      folder(A, { '0': 9 });
      folder(C, { '0': 9 });
      const report = await cleaner.sweep(NOW);
      expect(fs.readdirSync(path.join(ROOT, A))).toEqual(['0']);
      expect(report.removedFolders).toEqual([C]);
    });

    it('keeps an expired folder when Redis cannot say whether it was claimed', async () => {
      const { cleaner, redis, logs } = setup();
      redis.keyExists.mockRejectedValue(new Error('redis down'));
      folder(A, { '0': 9 });
      const report = await cleaner.sweep(NOW);
      expect(fs.readdirSync(path.join(ROOT, A))).toEqual(['0']);
      expect(report.removedFolders).toEqual([]);
      expect(logs.error).toHaveBeenCalledWith(expect.stringContaining('redis down'), 'upload/cleaner');
    });

    it('an empty folder expires from its own time', async () => {
      const { cleaner } = setup();
      folder(A, {}, 8);
      folder(C, {}, 2);
      const report = await cleaner.sweep(NOW);
      expect(fs.existsSync(path.join(ROOT, A))).toBe(false);
      expect(fs.existsSync(path.join(ROOT, C))).toBe(true);
      expect(report.removedFolders).toEqual([A]);
    });

    it('takes the retention from UPLOAD_PARTS_RETENTION_DAYS', async () => {
      const { cleaner } = setup({ UPLOAD_PARTS_RETENTION_DAYS: '3' });
      folder(A, { '0': 4 });
      folder(C, { '0': 2 });
      await cleaner.sweep(NOW);
      expect(fs.existsSync(path.join(ROOT, A))).toBe(false);
      expect(fs.existsSync(path.join(ROOT, C))).toBe(true);
    });

    it('a retention below one day is not taken (7 days instead): a running upload keeps its parts', async () => {
      const { cleaner } = setup({ UPLOAD_PARTS_RETENTION_DAYS: '0.01' });
      folder(A, { '0': 2 });
      await cleaner.sweep(NOW);
      expect(fs.readdirSync(path.join(ROOT, A))).toEqual(['0']);
    });

    it('a part still arriving keeps an otherwise expired folder', async () => {
      const { cleaner } = setup();
      folder(A, { '0': 9, '1.ab12.part': 0.01 });
      const report = await cleaner.sweep(NOW);
      expect(fs.readdirSync(path.join(ROOT, A)).sort()).toEqual(['0', '1.ab12.part']);
      expect(report.removedFolders).toEqual([]);
    });
  });

  describe('stray parts', () => {
    it('removes <n>.<random>.part (and a checksum\'s temporary file) older than a day from a live upload; keeps younger ones', async () => {
      const { cleaner, logs } = setup();
      folder(A, { '0': 0.1, '1.aa.part': 2, '2.bb.part': 0.5, '3.sha256.cc.tmp': 2 });
      const report = await cleaner.sweep(NOW);
      expect(fs.readdirSync(path.join(ROOT, A)).sort()).toEqual(['0', '2.bb.part']);
      expect(report.removedStrayParts.sort()).toEqual([`${A}/1.aa.part`, `${A}/3.sha256.cc.tmp`]);
      expect(logs.info).toHaveBeenCalledWith(expect.stringContaining(`removed stray part ${A}/1.aa.part`), 'upload/cleaner');
    });

    it('removing a stray part does not make an empty folder look recent (its expiry is from before the sweep)', async () => {
      const { cleaner } = setup();
      folder(A, { '1.aa.part': 9 }, 9);
      await cleaner.sweep(NOW);
      expect(fs.existsSync(path.join(ROOT, A))).toBe(false);
    });
  });

  describe('what it never touches', () => {
    it('anything outside the chunk root: documents, other folders, a folder with a similar name', async () => {
      const { cleaner } = setup();
      const keep = ['assets/doc/caseX/file_1.PDF', 'assets/other/0', 'assets/upload-chunks-old/x/0', 'outside/0'];
      for (const f of keep) {
        fs.mkdirSync(path.dirname(f), { recursive: true });
        fs.writeFileSync(f, 'keep');
        age(f, 30);
        age(path.dirname(f), 30);
      }
      folder(A, { '0': 9 });
      const report = await cleaner.sweep(NOW);
      expect(report.removedFolders).toEqual([A]); // it did run
      for (const f of keep) expect(fs.readFileSync(f, 'utf8')).toBe('keep');
    });

    it('a file lying directly in the chunk root, and a folder whose name could not be an upload identifier', async () => {
      const { cleaner } = setup();
      fs.mkdirSync(ROOT, { recursive: true });
      fs.writeFileSync(path.join(ROOT, 'stray-file'), 'keep');
      age(path.join(ROOT, 'stray-file'), 30);
      folder('a..b', { '0': 30 });
      await cleaner.sweep(NOW);
      expect(fs.readFileSync(path.join(ROOT, 'stray-file'), 'utf8')).toBe('keep');
      expect(fs.readdirSync(path.join(ROOT, 'a..b'))).toEqual(['0']);
    });

    it('a link in the chunk root named like an upload: not followed, not removed, its target untouched', async () => {
      const { cleaner } = setup();
      fs.mkdirSync('outside', { recursive: true });
      fs.writeFileSync('outside/0', 'precious');
      age('outside/0', 30);
      age('outside', 30);
      fs.mkdirSync(ROOT, { recursive: true });
      fs.symlinkSync(path.resolve('outside'), path.join(ROOT, C), 'junction');
      const report = await cleaner.sweep(NOW);
      expect(report.removedFolders).toEqual([]);
      expect(fs.lstatSync(path.join(ROOT, C)).isSymbolicLink()).toBe(true);
      expect(fs.readFileSync('outside/0', 'utf8')).toBe('precious');
    });

    it('an expired folder holding a link (even one named like a part) is left whole; the link\'s target untouched', async () => {
      const { cleaner, logs } = setup();
      fs.mkdirSync('outside', { recursive: true });
      fs.writeFileSync('outside/precious', 'precious');
      age('outside/precious', 30);
      const dir = folder(A, { '0': 9 });
      fs.symlinkSync(path.resolve('outside'), path.join(dir, '5'), 'junction');
      age(dir, 30);
      const report = await cleaner.sweep(NOW);
      expect(report.removedFolders).toEqual([]);
      expect(fs.readdirSync(dir).sort()).toEqual(['0', '5']);
      expect(fs.readFileSync('outside/precious', 'utf8')).toBe('precious');
      expect(logs.warn).toHaveBeenCalledWith(expect.stringContaining(`kept ${A}`), 'upload/cleaner');
    });

    it('an expired folder holding a file it does not recognise is left whole', async () => {
      const { cleaner } = setup();
      folder(B, { '0': 9, 'notes.txt': 9 });
      const report = await cleaner.sweep(NOW);
      expect(report.removedFolders).toEqual([]);
      expect(fs.readdirSync(path.join(ROOT, B)).sort()).toEqual(['0', 'notes.txt']);
    });

    it('has no database access (G9): it is built from the settings, Redis and the log only', () => {
      const params: unknown[] = Reflect.getMetadata('design:paramtypes', UploadCleanerService) ?? [];
      expect(params).toHaveLength(3);
      expect(params).not.toContain(DbService);
    });

    it('does nothing when there is no chunk root yet', async () => {
      const { cleaner, logs } = setup();
      await expect(cleaner.sweep(NOW)).resolves.toEqual({ removedFolders: [], removedStrayParts: [] });
      expect(logs.error).not.toHaveBeenCalled();
    });
  });

  describe('when it runs', () => {
    it('is off by default: no timer, nothing removed', async () => {
      jest.useFakeTimers();
      const { cleaner, logs } = setup();
      const sweep = jest.spyOn(cleaner, 'sweep').mockResolvedValue({ removedFolders: [], removedStrayParts: [] });
      cleaner.onModuleInit();
      jest.advanceTimersByTime(5 * 3600 * 1000);
      expect(sweep).not.toHaveBeenCalled();
      expect(logs.info).toHaveBeenCalledWith(expect.stringMatching(/cleaner is off/), 'upload/cleaner');
      cleaner.onModuleDestroy();
    });

    it.each(['1', 'yes', 'false', '', 'on'])('stays off for UPLOAD_CLEANER_ENABLED=%j (also with UPLOAD_CLEANER_MODE=on)', (value) => {
      jest.useFakeTimers();
      const { cleaner } = setup({ UPLOAD_CLEANER_MODE: 'on', UPLOAD_CLEANER_ENABLED: value });
      const sweep = jest.spyOn(cleaner, 'sweep').mockResolvedValue({ removedFolders: [], removedStrayParts: [] });
      cleaner.onModuleInit();
      jest.advanceTimersByTime(3 * 3600 * 1000);
      expect(sweep).not.toHaveBeenCalled();
      cleaner.onModuleDestroy();
    });

    it('with UPLOAD_CLEANER_MODE=on and UPLOAD_CLEANER_ENABLED=true, sweeps every hour until the app stops', () => {
      jest.useFakeTimers();
      const { cleaner, logs } = setup({ UPLOAD_CLEANER_MODE: 'on', UPLOAD_CLEANER_ENABLED: 'true' });
      const sweep = jest.spyOn(cleaner, 'sweep').mockResolvedValue({ removedFolders: [], removedStrayParts: [] });
      cleaner.onModuleInit();
      expect(logs.info).toHaveBeenCalledWith(expect.stringMatching(/cleaner is on: every hour, parts kept 7 days/), 'upload/cleaner');
      jest.advanceTimersByTime(3600 * 1000 - 1);
      expect(sweep).not.toHaveBeenCalled();
      jest.advanceTimersByTime(1);
      expect(sweep).toHaveBeenCalledTimes(1);
      jest.advanceTimersByTime(3600 * 1000);
      expect(sweep).toHaveBeenCalledTimes(2);
      cleaner.onModuleDestroy();
      jest.advanceTimersByTime(5 * 3600 * 1000);
      expect(sweep).toHaveBeenCalledTimes(2);
    });

    it('a sweep that fails is logged and does not stop the next one', async () => {
      jest.useFakeTimers();
      const { cleaner, logs } = setup({ UPLOAD_CLEANER_MODE: 'on', UPLOAD_CLEANER_ENABLED: 'TRUE' });
      const sweep = jest.spyOn(cleaner, 'sweep').mockRejectedValueOnce(new Error('disk gone')).mockResolvedValue({ removedFolders: [], removedStrayParts: [] });
      cleaner.onModuleInit();
      await jest.advanceTimersByTimeAsync(3600 * 1000);
      expect(logs.error).toHaveBeenCalledWith(expect.stringContaining('disk gone'), 'upload/cleaner');
      await jest.advanceTimersByTimeAsync(3600 * 1000);
      expect(sweep).toHaveBeenCalledTimes(2);
      cleaner.onModuleDestroy();
    });

    it('two sweeps never run at once', async () => {
      const { cleaner } = setup();
      folder(A, { '0': 9 });
      const [first, second] = await Promise.all([cleaner.sweep(NOW), cleaner.sweep(NOW)]);
      expect([...first.removedFolders, ...second.removedFolders]).toEqual([A]);
    });

    it('is a provider of the upload app', () => {
      expect(Reflect.getMetadata('providers', UploadModule)).toContain(UploadCleanerService);
    });
  });
});
