/**
 * Owner decision D2 (2026-12-18): the cleaner's DRY RUN. With UPLOAD_CLEANER_MODE=dry-run, every hour (the cleaner's
 * schedule) a report says what the cleaner WOULD remove, and nothing is removed:
 *  - what: unfinished uploads whose part folder had no activity for the retention (7 days by default), with no part
 *    arriving, not being completed (`upload-complete/<identifier>` in Redis), and not saved or linked to a saved document
 *    (UploadDetail, read-only, when the upload file is known from `upload-record/<identifier>`);
 *  - the numbers: upload sessions (batches), upload files, part folders, part files, recoverable bytes, oldest and
 *    newest last activity; the list of the uploads (first 200, oldest first) with identifier, case, batch, upload
 *    file, file name, last activity and bytes;
 *  - where: logs/upload-cleaner/dry-run-latest.json (no secret) and GET upload/cleaner/report (super admins);
 *  - one summary line per run in the log.
 * It never deletes a file, never writes to Redis, never writes a database row: every test below checks it with mocks
 * that record every call. Each test runs in its own empty temp working directory (the chunk root is relative to it).
 */
import 'reflect-metadata';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { CleanerCandidate, UploadCleanerService, UploadCleanerSurvey } from './upload-cleaner.service';
import {
  DRY_RUN_LIST_CAP, DRY_RUN_REPORT_FILE, DRY_RUN_UPLOAD_FILES_SQL, DryRunReport, UploadCleanerDryRunService,
} from './upload-cleaner.dry-run.service';
import { UploadModule } from '../../upload.module';
import { UploadCleanerController } from '../../controllers/upload-cleaner/upload-cleaner.controller';

const DAY = 24 * 3600 * 1000;
const NOW = Date.parse('2026-12-18T12:00:00Z');
const ROOT = 'assets/upload-chunks';
const iso = (ms: number) => new Date(ms).toISOString();
const ago = (days: number) => NOW - days * DAY;

const CASE1 = '11111111-1111-4111-8111-111111111111';
const CASE2 = '22222222-2222-4222-8222-222222222222';
const UP1 = 'a1a1a1a1-0000-4000-8000-000000000001';
const UP2 = 'a2a2a2a2-0000-4000-8000-000000000002';
const UD_A = 'd1d1d1d1-0000-4000-8000-00000000000a';
const UD_E = 'd1d1d1d1-0000-4000-8000-00000000000e';
const DOC = 'b0b0b0b0-0000-4000-8000-000000000001';

const A = 'Exhibit 7 (final).pdf_aaaaaaaa-0000-4000-8000-000000000001';
const B = 'file_1a2b3c.PDF_bbbbbbbb-0000-4000-8000-000000000002';
const C = 'cccccccc-0000-4000-8000-000000000003'; // venue identifier: no file name in it
const E = 'Witness statement.docx_eeeeeeee-0000-4000-8000-000000000005';

const SECRETS: Record<string, string> = {
  DB_PASSWORD: 'db-secret-value-1', REDIS_PASSWORD: 'redis-secret-value-2', JWT_SECRET: 'jwt-secret-value-3',
  DO_SPACES_SECRET: 'spaces-secret-value-4', REDIS_URL: 'redis://:redis-secret-value-2@10.0.0.1:6379',
};

/** A part folder whose files have the given [age in days, size in bytes]; the folder's own time is set last. */
function folder(id: string, files: Record<string, [number, number]>, folderDays = 30): string {
  const dir = path.join(ROOT, id);
  fs.mkdirSync(dir, { recursive: true });
  for (const [name, [days, bytes]] of Object.entries(files)) {
    const file = path.join(dir, name);
    fs.writeFileSync(file, Buffer.alloc(bytes, 120));
    fs.utimesSync(file, new Date(ago(days)), new Date(ago(days)));
  }
  fs.utimesSync(dir, new Date(ago(folderDays)), new Date(ago(folderDays)));
  return dir;
}

/** Every file and folder under the working directory, with its size (files) — to show nothing changed. */
function tree(root = '.'): string[] {
  const out: string[] = [];
  const walk = (dir: string) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      out.push(entry.isDirectory() ? `${full}/` : `${full} ${fs.statSync(full).size} ${fs.statSync(full).mtimeMs}`);
      if (entry.isDirectory()) walk(full);
    }
  };
  walk(root);
  return out.sort();
}

/** A stand-in that answers `answers` and records the name of EVERY method called on it (writes included). */
function recorder<T extends Record<string, (...args: any[]) => any>>(answers: T) {
  const calls: { name: string; args: any[] }[] = [];
  const target: Record<string, any> = {};
  const proxy = new Proxy(target, {
    get(_t, name: string | symbol) {
      if (typeof name !== 'string' || name === 'then') return undefined;
      return (...args: any[]) => {
        calls.push({ name, args });
        return answers[name] ? answers[name](...args) : Promise.resolve(undefined);
      };
    },
  });
  return { proxy: proxy as any, calls, names: () => [...new Set(calls.map((c) => c.name))].sort() };
}

interface Row { nUDid: string; nUPid: string | null; cName: string | null; cStatus: string | null; nBundledetailid: string | null; nCaseid: string | null }

function setup(opts: {
  env?: Record<string, string>; records?: Record<string, { c: string; up: string; ud?: string | null }>;
  claims?: string[]; rows?: Row[]; db?: (sql: string, params: any[]) => Promise<any>; redisFails?: boolean;
} = {}) {
  const env = { ...SECRETS, UPLOAD_CLEANER_MODE: 'dry-run', ...(opts.env ?? {}) };
  const config = { get: (k: string) => env[k] };
  const records = opts.records ?? {};
  const redis = recorder({
    getValue: async (key: string) => {
      const id = key.startsWith('upload-record/') ? key.slice('upload-record/'.length) : null;
      const r = id !== null ? records[id] : undefined;
      return r ? JSON.stringify({ c: r.c, up: r.up, ud: r.ud ?? null }) : null;
    },
    keyExists: async (key: string) => {
      if (opts.redisFails) throw new Error('redis down');
      return (opts.claims ?? []).includes(key) ? 1 : 0;
    },
  });
  const rows = opts.rows ?? [];
  const db = recorder({
    rowQuery: opts.db ?? (async (_sql: string, params: any[]) => ({
      success: true, data: rows.filter((r) => (params[0] as string[]).includes(r.nUDid)),
    })),
  });
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const cleaner = new UploadCleanerService(config as any, redis.proxy, logs as any);
  const dryRun = new UploadCleanerDryRunService(config as any, cleaner, redis.proxy, db.proxy, logs as any);
  return { cleaner, dryRun, redis, db, logs, config };
}

/** A survey that found only `candidates` (for the in-memory tests). */
const survey = (candidates: CleanerCandidate[]): UploadCleanerSurvey => ({
  retentionDays: 7, candidates, strayParts: { count: 0, bytes: 0 },
  kept: { recentActivity: 0, partArriving: 0, beingCompleted: 0, unexpectedContent: 0, notReadable: 0 },
});

const row = (nUDid: string, over: Partial<Row> = {}): Row => ({
  nUDid, nUPid: UP1, cName: null, cStatus: 'F', nBundledetailid: null, nCaseid: CASE1, ...over,
});

describe('upload cleaner dry run (D2, 2026-12-18)', () => {
  let home: string;
  let work: string;
  beforeAll(() => { home = process.cwd(); });
  beforeEach(() => {
    work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-cleaner-dry-'));
    process.chdir(work);
  });
  afterEach(() => {
    jest.restoreAllMocks();
    jest.useRealTimers();
    process.chdir(home);
    fs.rmSync(work, { recursive: true, force: true });
  });

  describe('removes nothing', () => {
    it('no file or folder is deleted or changed, Redis is only read, the database only read with the one SELECT', async () => {
      const { cleaner, dryRun, redis, db } = setup({
        records: { [A]: { c: CASE1, up: UP1, ud: UD_A } }, rows: [row(UD_A)], claims: [],
      });
      folder(A, { '0': [9, 10], '1': [8, 20], '0.sha256': [9, 64] });
      folder(B, { '0': [30, 5] });
      folder(E, { '0': [2, 5], '1.aa11.part': [2, 4] }); // recent, with a stray part the real cleaner would remove
      const before = tree();
      const unlink = jest.spyOn(fs.promises, 'unlink');
      const rm = jest.spyOn(fs.promises, 'rm');
      const rmdir = jest.spyOn(fs.promises, 'rmdir');
      const rename = jest.spyOn(fs.promises, 'rename');
      const unlinkSync = jest.spyOn(fs, 'unlinkSync');
      const rmSync = jest.spyOn(fs, 'rmSync');
      const rmdirSync = jest.spyOn(fs, 'rmdirSync');
      const sweep = jest.spyOn(cleaner, 'sweep');

      const report = await dryRun.run(NOW);

      expect(report?.summary.partFolders).toBe(2); // it did find what the cleaner would remove
      for (const spy of [unlink, rm, rmdir, rename, unlinkSync, rmSync, rmdirSync, sweep]) expect(spy).not.toHaveBeenCalled();
      // The only change on disk is the report itself, under logs/.
      expect(tree().filter((e) => !e.startsWith('logs'))).toEqual(before);
      expect(redis.names()).toEqual(['getValue', 'keyExists']);
      expect(db.names()).toEqual(['rowQuery']);
      for (const call of db.calls) expect(call.args[0]).toBe(DRY_RUN_UPLOAD_FILES_SQL);
    });

    it('the one database statement is a single read-only SELECT', () => {
      const sql = DRY_RUN_UPLOAD_FILES_SQL.trim();
      expect(sql).toMatch(/^SELECT\b/i);
      expect(sql).not.toContain(';');
      expect(sql).not.toMatch(/\b(INSERT|UPDATE|DELETE|TRUNCATE|DROP|ALTER|CREATE|GRANT|REVOKE|MERGE|CALL|COPY|LOCK|DO|EXECUTE|PERFORM|NOTIFY)\b/i);
      expect(sql).not.toMatch(/\bet_\w+\s*\(/i); // no procedure (et_upload_mark_ended both finds and marks)
      expect(sql).not.toMatch(/FOR\s+(UPDATE|SHARE)/i);
    });

    it('does not tell the expiry listeners anything (nothing is marked expired)', async () => {
      const { cleaner, dryRun } = setup();
      const heard = jest.fn(async () => undefined);
      cleaner.onExpired(heard);
      folder(B, { '0': [30, 5] });
      await dryRun.run(NOW);
      expect(heard).not.toHaveBeenCalled();
      expect(fs.readdirSync(path.join(ROOT, B))).toEqual(['0']);
    });

    it('no known upload file: the database is not asked at all', async () => {
      const { dryRun, db } = setup();
      folder(C, { '0': [20, 3] });
      const report = await dryRun.run(NOW);
      expect(report?.summary.partFolders).toBe(1);
      expect(db.calls).toEqual([]);
    });
  });

  describe('what is reported, what is left out', () => {
    it('the 7-day boundary: exactly 7 days since the last activity is kept; a minute more is reported', async () => {
      const { dryRun } = setup();
      const X = 'x.pdf_00000000-0000-4000-8000-0000000000a1';
      const Y = 'y.pdf_00000000-0000-4000-8000-0000000000a2';
      const Z = 'z.pdf_00000000-0000-4000-8000-0000000000a3';
      folder(X, { '0': [7, 1] });
      folder(Y, { '0': [7 + 60_000 / DAY, 1] });
      folder(Z, { '0': [7 - 60_000 / DAY, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads.map((u) => u.identifier)).toEqual([Y]);
      expect(report?.excluded.recentActivity).toBe(2);
      expect(report?.lastActivityBefore).toBe(iso(ago(7)));
    });

    it('takes the retention from UPLOAD_PARTS_RETENTION_DAYS, as the cleaner does', async () => {
      const { dryRun } = setup({ env: { UPLOAD_PARTS_RETENTION_DAYS: '3' } });
      folder(B, { '0': [4, 1] });
      folder(E, { '0': [2, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.retentionDays).toBe(3);
      expect(report?.uploads.map((u) => u.identifier)).toEqual([B]);
    });

    it('active uploads are left out: recent activity, a part still arriving, a completion running', async () => {
      const R = 'r.pdf_00000000-0000-4000-8000-0000000000b1';
      const P = 'p.pdf_00000000-0000-4000-8000-0000000000b2';
      const Q = 'q.pdf_00000000-0000-4000-8000-0000000000b3';
      const { dryRun } = setup({ claims: [`upload-complete/${Q}`] });
      folder(R, { '0': [40, 1], '1': [6.9, 1] });
      folder(P, { '0': [9, 1], '1.ab12.part': [0.01, 1] });
      folder(Q, { '0': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads).toEqual([]);
      expect(report?.excluded).toEqual(expect.objectContaining({ recentActivity: 1, partArriving: 1, beingCompleted: 1 }));
      expect(report?.summary.partFolders).toBe(0);
    });

    it.each(['C', 'V', 'CF', 'OF'])('a completed upload (UploadDetail status %s) is left out', async (cStatus) => {
      const { dryRun } = setup({ records: { [A]: { c: CASE1, up: UP1, ud: UD_A } }, rows: [row(UD_A, { cStatus })] });
      folder(A, { '0': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads).toEqual([]);
      expect(report?.excluded.savedDocument).toBe(1);
    });

    it('an upload linked to a saved document is left out, whatever its status', async () => {
      const { dryRun } = setup({
        records: { [A]: { c: CASE1, up: UP1, ud: UD_A } }, rows: [row(UD_A, { cStatus: 'F', nBundledetailid: DOC })],
      });
      folder(A, { '0': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads).toEqual([]);
      expect(report?.excluded.savedDocument).toBe(1);
    });

    it('an unfinished, cancelled or expired upload file with no document is reported, with its status', async () => {
      const { dryRun } = setup({
        records: { [A]: { c: CASE1, up: UP1, ud: UD_A }, [E]: { c: CASE1, up: UP1, ud: UD_E } },
        rows: [row(UD_A, { cStatus: 'F' }), row(UD_E, { cStatus: 'X' })],
      });
      folder(A, { '0': [9, 1] });
      folder(E, { '0': [10, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads.map((u) => [u.identifier, u.cStatus])).toEqual([[E, 'X'], [A, 'F']]);
      expect(report?.excluded.savedDocument).toBe(0);
    });

    it('a folder holding something that is not part of an upload is left out (the cleaner keeps it whole)', async () => {
      const { dryRun } = setup();
      folder(B, { '0': [9, 1], 'notes.txt': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads).toEqual([]);
      expect(report?.excluded.unexpectedContent).toBe(1);
    });

    it('Redis cannot say whether an upload is being completed: it is left out (the cleaner would keep it), and logged', async () => {
      const { dryRun, logs } = setup({ redisFails: true });
      folder(B, { '0': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads).toEqual([]);
      expect(report?.excluded.notReadable).toBe(1);
      expect(logs.error).toHaveBeenCalledWith(expect.stringContaining('redis down'), 'upload/cleaner');
    });

    it('the database cannot be read: the uploads are reported but flagged as not checked against documents; logged', async () => {
      const { dryRun, logs } = setup({
        records: { [A]: { c: CASE1, up: UP1, ud: UD_A } },
        db: async () => ({ success: false, error: 'connection refused' }),
      });
      folder(A, { '0': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads.map((u) => [u.identifier, u.bDocumentChecked])).toEqual([[A, false]]);
      expect(report?.summary.notCheckedAgainstDocuments).toBe(1);
      expect(logs.warn).toHaveBeenCalledWith(expect.stringContaining('connection refused'), 'upload/cleaner');
    });

    it('a database call that throws is handled the same way', async () => {
      const { dryRun } = setup({
        records: { [A]: { c: CASE1, up: UP1, ud: UD_A } },
        db: async () => { throw new Error('pool ended'); },
      });
      folder(A, { '0': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.uploads.map((u) => u.bDocumentChecked)).toEqual([false]);
    });
  });

  describe('the report', () => {
    it('the numbers: sessions, upload files, part folders, part files, recoverable bytes, oldest and newest activity', async () => {
      const R = 'r.pdf_00000000-0000-4000-8000-0000000000c1';
      const { dryRun } = setup({
        records: {
          [A]: { c: CASE1, up: UP1, ud: UD_A },
          [B]: { c: CASE1, up: UP1 }, // batch known, upload file not
          [E]: { c: CASE2, up: UP2, ud: UD_E },
        },
        rows: [row(UD_A, { cName: 'Exhibit 7 (final).pdf' }), row(UD_E, { nUPid: UP2, nCaseid: CASE2, cName: 'Witness statement.docx' })],
      });
      folder(A, { '0': [9, 10], '1': [8, 20], '0.sha256': [9, 64] }); // 94 bytes, 3 files, last activity 8 days
      folder(B, { '0': [30, 5] }); // 5 bytes
      folder(E, { '0': [12, 7] }); // 7 bytes
      folder(C, { '0': [20, 3], '1.aa.part': [15, 4] }); // 7 bytes, 2 files: a cut-off part goes with its folder
      folder(R, { '0': [1, 50], '1.bb.part': [2, 4] }); // recent: kept, its stray part counted apart

      const report = (await dryRun.run(NOW)) as DryRunReport;

      expect(report.mode).toBe('dry-run');
      expect(report.bNothingRemoved).toBe(true);
      expect(report.generatedAt).toBe(iso(NOW));
      expect(report.retentionDays).toBe(7);
      expect(report.summary).toEqual({
        uploadSessions: 2, // UP1 (A, B) and UP2 (E)
        uploadsWithoutKnownSession: 1, // C
        uploadFiles: 4, // UD_A, UD_E, and B and C (each one file, its upload file not known)
        partFolders: 4,
        partFiles: 7,
        recoverableBytes: 94 + 5 + 7 + 7,
        oldestLastActivity: iso(ago(30)),
        newestLastActivity: iso(ago(8)),
        notCheckedAgainstDocuments: 2, // B and C: no upload file known
      });
      expect(report.excluded).toEqual({
        recentActivity: 1, partArriving: 0, beingCompleted: 0, savedDocument: 0, unexpectedContent: 0, notReadable: 0,
      });
      expect(report.strayParts).toEqual({ count: 1, bytes: 4 });
      expect(report.listCap).toBe(DRY_RUN_LIST_CAP);
      expect(report.listed).toBe(4);
      expect(report.truncated).toBe(false);
      expect(report.uploads).toEqual([
        {
          identifier: B, nCaseid: CASE1, nUPid: UP1, nUDid: null, cFileName: 'file_1a2b3c.PDF', cStatus: null,
          lastActivity: iso(ago(30)), bytes: 5, partFiles: 1, bDocumentChecked: false,
        },
        {
          identifier: C, nCaseid: null, nUPid: null, nUDid: null, cFileName: null, cStatus: null,
          lastActivity: iso(ago(20)), bytes: 7, partFiles: 2, bDocumentChecked: false,
        },
        {
          identifier: E, nCaseid: CASE2, nUPid: UP2, nUDid: UD_E, cFileName: 'Witness statement.docx', cStatus: 'F',
          lastActivity: iso(ago(12)), bytes: 7, partFiles: 1, bDocumentChecked: true,
        },
        {
          identifier: A, nCaseid: CASE1, nUPid: UP1, nUDid: UD_A, cFileName: 'Exhibit 7 (final).pdf', cStatus: 'F',
          lastActivity: iso(ago(8)), bytes: 94, partFiles: 3, bDocumentChecked: true,
        },
      ]);
    });

    it('nothing to remove: zeros, no dates, an empty list', async () => {
      const { dryRun } = setup();
      const report = (await dryRun.run(NOW)) as DryRunReport;
      expect(report.summary).toEqual({
        uploadSessions: 0, uploadsWithoutKnownSession: 0, uploadFiles: 0, partFolders: 0, partFiles: 0, recoverableBytes: 0,
        oldestLastActivity: null, newestLastActivity: null, notCheckedAgainstDocuments: 0,
      });
      expect(report.uploads).toEqual([]);
      expect(report.truncated).toBe(false);
    });

    it(`the list holds the first ${DRY_RUN_LIST_CAP} uploads, oldest first; the numbers count every one`, async () => {
      const { cleaner, dryRun } = setup();
      // In memory (the cleaner's survey stubbed): thousands of folders on disk would only slow the suite down.
      const ids: string[] = [];
      const candidates: CleanerCandidate[] = [];
      for (let i = 0; i < DRY_RUN_LIST_CAP + 5; i++) {
        const id = `f${i}.pdf_00000000-0000-4000-8000-${String(i).padStart(12, '0')}`;
        ids.push(id);
        candidates.push({ identifier: id, lastActivity: ago(8 + i / 100), partFiles: 1, bytes: 1 });
      }
      jest.spyOn(cleaner, 'survey').mockResolvedValue(survey(candidates));
      const report = (await dryRun.run(NOW)) as DryRunReport;
      expect(report.summary.partFolders).toBe(DRY_RUN_LIST_CAP + 5);
      expect(report.summary.recoverableBytes).toBe(DRY_RUN_LIST_CAP + 5);
      expect(report.listed).toBe(DRY_RUN_LIST_CAP);
      expect(report.truncated).toBe(true);
      expect(report.uploads).toHaveLength(DRY_RUN_LIST_CAP);
      expect(report.uploads[0].identifier).toBe(ids[ids.length - 1]); // the oldest
    });

    it('the upload file and batch are read in groups of at most 1,000 per database call', async () => {
      const records: Record<string, { c: string; up: string; ud: string }> = {};
      const candidates: CleanerCandidate[] = [];
      for (let i = 0; i < 1001; i++) {
        const id = `g${i}.pdf_00000000-0000-4000-8000-${String(i).padStart(12, '0')}`;
        records[id] = { c: CASE1, up: UP1, ud: `d0000000-0000-4000-8000-${String(i).padStart(12, '0')}` };
        candidates.push({ identifier: id, lastActivity: ago(9), partFiles: 1, bytes: 1 });
      }
      const { cleaner, dryRun, db } = setup({ records });
      jest.spyOn(cleaner, 'survey').mockResolvedValue(survey(candidates));
      await dryRun.run(NOW);
      expect(db.calls.map((c) => (c.args[1][0] as string[]).length)).toEqual([1000, 1]);
    });

    it(`is written to ${DRY_RUN_REPORT_FILE}, without any secret of the settings`, async () => {
      const { dryRun } = setup({ records: { [A]: { c: CASE1, up: UP1, ud: UD_A } }, rows: [row(UD_A)] });
      folder(A, { '0': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(DRY_RUN_REPORT_FILE.split(path.sep).join('/')).toBe('logs/upload-cleaner/dry-run-latest.json');
      const text = fs.readFileSync(DRY_RUN_REPORT_FILE, 'utf8');
      expect(JSON.parse(text)).toEqual(report);
      for (const secret of Object.values(SECRETS)) expect(text).not.toContain(secret);
    });

    it('a report that cannot be written is logged; the run still answers it', async () => {
      const { dryRun, logs } = setup();
      fs.mkdirSync('logs', { recursive: true });
      fs.writeFileSync(path.join('logs', 'upload-cleaner'), 'a file where the folder should be');
      folder(B, { '0': [9, 1] });
      const report = await dryRun.run(NOW);
      expect(report?.summary.partFolders).toBe(1);
      expect(logs.warn).toHaveBeenCalledWith(expect.stringContaining('could not be written'), 'upload/cleaner');
      expect(await dryRun.latestReport()).toEqual(report);
    });

    it('one summary line in the log per run, saying nothing was removed', async () => {
      const { dryRun, logs } = setup();
      folder(B, { '0': [9, 1] });
      await dryRun.run(NOW);
      await dryRun.run(NOW);
      const lines = logs.info.mock.calls.filter(([msg, topic]) => topic === 'upload/cleaner' && /dry-run/.test(msg));
      expect(lines).toHaveLength(2);
      expect(lines[0][0]).toMatch(/nothing was removed/);
      expect(lines[0][0]).toMatch(/1 part folder/);
    });

    it('latestReport(): the last run; after a restart, the file; null when there is none or it cannot be read', async () => {
      const first = setup();
      expect(await first.dryRun.latestReport()).toBeNull();
      folder(B, { '0': [9, 1] });
      const report = await first.dryRun.run(NOW);
      expect(await first.dryRun.latestReport()).toEqual(report);
      const restarted = setup();
      expect(await restarted.dryRun.latestReport()).toEqual(report);
      fs.writeFileSync(DRY_RUN_REPORT_FILE, '{ not json');
      expect(await setup().dryRun.latestReport()).toBeNull();
    });

    it('two runs never at once: the second answers null and does nothing', async () => {
      const { dryRun, logs } = setup();
      folder(B, { '0': [9, 1] });
      const [a, b] = await Promise.all([dryRun.run(NOW), dryRun.run(NOW)]);
      expect([a, b].filter((r) => r === null)).toHaveLength(1);
      expect(logs.info.mock.calls.filter(([msg]) => /dry-run/.test(msg))).toHaveLength(1);
    });
  });

  describe('when it runs', () => {
    it('in dry-run mode: every hour, on the cleaner\'s schedule, until the app stops; a failed run is logged', async () => {
      jest.useFakeTimers();
      const { dryRun, logs } = setup({ env: { UPLOAD_CLEANER_MODE: 'dry-run' } });
      const run = jest.spyOn(dryRun, 'run').mockRejectedValueOnce(new Error('disk gone')).mockResolvedValue(null);
      dryRun.onModuleInit();
      expect(logs.info).toHaveBeenCalledWith(expect.stringMatching(/dry-run report every hour/), 'upload/cleaner');
      await jest.advanceTimersByTimeAsync(3600 * 1000 - 1);
      expect(run).not.toHaveBeenCalled();
      await jest.advanceTimersByTimeAsync(1);
      expect(run).toHaveBeenCalledTimes(1);
      expect(logs.error).toHaveBeenCalledWith(expect.stringContaining('disk gone'), 'upload/cleaner');
      await jest.advanceTimersByTimeAsync(3600 * 1000);
      expect(run).toHaveBeenCalledTimes(2);
      dryRun.onModuleDestroy();
      await jest.advanceTimersByTimeAsync(5 * 3600 * 1000);
      expect(run).toHaveBeenCalledTimes(2);
    });

    it.each([
      ['unset', {}],
      ['off', { UPLOAD_CLEANER_MODE: 'off' }],
      ['on (removal runs instead)', { UPLOAD_CLEANER_MODE: 'on', UPLOAD_CLEANER_ENABLED: 'true' }],
      ['unknown', { UPLOAD_CLEANER_MODE: 'dryrun' }],
    ])('mode %s: no dry run', (_label, env: Record<string, string>) => {
      jest.useFakeTimers();
      const { dryRun } = setup({ env: { UPLOAD_CLEANER_MODE: '', ...env } });
      const run = jest.spyOn(dryRun, 'run').mockResolvedValue(null);
      dryRun.onModuleInit();
      jest.advanceTimersByTime(5 * 3600 * 1000);
      expect(run).not.toHaveBeenCalled();
      dryRun.onModuleDestroy();
    });

    it('mode() answers the mode in force', () => {
      expect(setup({ env: { UPLOAD_CLEANER_MODE: 'dry-run' } }).dryRun.mode()).toBe('dry-run');
      expect(setup({ env: { UPLOAD_CLEANER_MODE: '' } }).dryRun.mode()).toBe('off');
    });

    it('is a provider of the upload app; its report route is one of the app\'s controllers (behind the sign-in check)', () => {
      expect(Reflect.getMetadata('providers', UploadModule)).toContain(UploadCleanerDryRunService);
      expect(Reflect.getMetadata('controllers', UploadModule)).toContain(UploadCleanerController);
    });
  });
});
