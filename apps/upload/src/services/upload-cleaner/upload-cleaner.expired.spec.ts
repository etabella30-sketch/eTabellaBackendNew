/**
 * Upload records 2026-12-17 (migration 17d): the cleaner tells who listens which unfinished uploads it removed, so their
 * upload files can be marked expired (et_upload_mark_ended, source 'cleaner'). The cleaner itself still has no database
 * access (G9): the listener is the upload-records wiring, and only when UPLOAD_RECORDS_ENABLED is on.
 *  - no listener: exactly as before;
 *  - a listener is called once per sweep with the identifiers removed (never with folders kept);
 *  - a listener that fails is logged; the sweep's report is unchanged.
 */
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { UploadCleanerService } from './upload-cleaner.service';

const DAY = 24 * 3600 * 1000;
const NOW = Date.parse('2026-12-17T12:00:00Z');
const ROOT = 'assets/upload-chunks';
const A = 'file_1a2b3c.PDF_aaaaaaaa-0000-4000-8000-000000000001';
const B = 'file_4d5e6f.PDF_bbbbbbbb-0000-4000-8000-000000000002';

function folder(id: string, days: number): void {
  const dir = path.join(ROOT, id);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, '0'), 'x');
  const t = new Date(NOW - days * DAY);
  fs.utimesSync(path.join(dir, '0'), t, t);
  fs.utimesSync(dir, t, t);
}

function setup() {
  const redis = { keyExists: jest.fn(async () => 0) };
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const cleaner = new UploadCleanerService({ get: () => undefined } as any, redis as any, logs as any);
  return { cleaner, logs };
}

describe('upload cleaner: who listens is told what expired', () => {
  let home: string;
  let work: string;
  beforeAll(() => { home = process.cwd(); });
  beforeEach(() => {
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-cleaner-expired-'));
    process.chdir(work);
  });
  afterEach(() => {
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  it('no listener: the sweep is as before', async () => {
    const { cleaner } = setup();
    folder(A, 9);
    expect(await cleaner.sweep(NOW)).toEqual({ removedFolders: [A], removedStrayParts: [] });
  });

  it('a listener gets the removed identifiers once per sweep, never a kept folder', async () => {
    const { cleaner } = setup();
    const heard: string[][] = [];
    cleaner.onExpired(async (ids) => { heard.push(ids); });
    folder(A, 9);
    folder(B, 2);
    await cleaner.sweep(NOW);
    expect(heard).toEqual([[A]]);
    await cleaner.sweep(NOW);
    expect(heard).toEqual([[A]]); // nothing more removed: not called again
  });

  it('a listener that fails is logged; the report is unchanged', async () => {
    const { cleaner, logs } = setup();
    cleaner.onExpired(async () => { throw new Error('db down'); });
    folder(A, 9);
    expect(await cleaner.sweep(NOW)).toEqual({ removedFolders: [A], removedStrayParts: [] });
    expect(logs.warn).toHaveBeenCalledWith(expect.stringContaining('db down'), 'upload/cleaner');
  });
});
