import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import {
  DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE,
  FIREBASE_SERVICE_ACCOUNT_FILE_ENV,
  describeFirebaseServiceAccountProblem,
  loadFirebaseServiceAccount,
} from './firebase-service-account';

/*
 * FB1 (2026-12-16): the Firebase service-account key is read when the app starts, never bundled into a build. These
 * tests use a fake key and an in-memory file reader: no real key file is read.
 */

const FAKE_KEY = '-----BEGIN PRIVATE KEY-----\nFAKEKEYFORTESTSONLY\n-----END PRIVATE KEY-----\n';
const ACCOUNT = Object.freeze({ type: 'service_account', project_id: 'demo', client_email: 'push@demo.test', private_key: FAKE_KEY });
const CWD = path.resolve('/srv/app');

function reader(files: Record<string, string | Error>) {
  const asked: string[] = [];
  return {
    asked,
    readFile: (file: string): string => {
      asked.push(file);
      const hit = files[file];
      if (hit instanceof Error) throw hit;
      if (hit === undefined) throw Object.assign(new Error(`ENOENT: no such file, open '${file}'`), { code: 'ENOENT' });
      return hit;
    },
  };
}

describe('loadFirebaseServiceAccount', () => {
  it('reads etabella-firebase.json in the working folder when no path is set', () => {
    const file = path.join(CWD, DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE);
    const r = reader({ [file]: JSON.stringify(ACCOUNT) });
    const loaded = loadFirebaseServiceAccount({ env: {}, cwd: CWD, readFile: r.readFile });
    expect(loaded).toEqual({ ok: true, path: file, account: ACCOUNT });
    expect(r.asked).toEqual([file]);
  });

  it('reads the file FIREBASE_SERVICE_ACCOUNT_FILE names, relative to the working folder or absolute', () => {
    const relative = path.join(CWD, 'keys', 'fcm.json');
    const absolute = path.resolve('/etc/etabella/fcm.json');
    const r = reader({ [relative]: JSON.stringify(ACCOUNT), [absolute]: JSON.stringify(ACCOUNT) });
    expect(loadFirebaseServiceAccount({ env: { [FIREBASE_SERVICE_ACCOUNT_FILE_ENV]: 'keys/fcm.json' }, cwd: CWD, readFile: r.readFile }))
      .toMatchObject({ ok: true, path: relative });
    expect(loadFirebaseServiceAccount({ env: { [FIREBASE_SERVICE_ACCOUNT_FILE_ENV]: `  ${absolute}  ` }, cwd: CWD, readFile: r.readFile }))
      .toMatchObject({ ok: true, path: absolute });
    expect(r.asked).toEqual([relative, absolute]);
  });

  it('falls back to the default file when the variable is blank', () => {
    const file = path.join(CWD, DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE);
    const r = reader({ [file]: JSON.stringify(ACCOUNT) });
    expect(loadFirebaseServiceAccount({ env: { [FIREBASE_SERVICE_ACCOUNT_FILE_ENV]: '   ' }, cwd: CWD, readFile: r.readFile })).toMatchObject({ ok: true, path: file });
  });

  it('uses process.env, process.cwd() and the file system when nothing is given', () => {
    const before = process.env[FIREBASE_SERVICE_ACCOUNT_FILE_ENV];
    process.env[FIREBASE_SERVICE_ACCOUNT_FILE_ENV] = path.join(__dirname, 'no-such-firebase-key-for-tests.json');
    try {
      expect(loadFirebaseServiceAccount()).toEqual({ ok: false, reason: 'missing', path: path.join(__dirname, 'no-such-firebase-key-for-tests.json') });
    } finally {
      if (before === undefined) delete process.env[FIREBASE_SERVICE_ACCOUNT_FILE_ENV];
      else process.env[FIREBASE_SERVICE_ACCOUNT_FILE_ENV] = before;
    }
  });

  it('reads a real file from disk (a fake key in a temp folder)', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'fb1-key-'));
    const file = path.join(dir, 'fcm.json');
    fs.writeFileSync(file, JSON.stringify(ACCOUNT));
    try {
      expect(loadFirebaseServiceAccount({ env: { [FIREBASE_SERVICE_ACCOUNT_FILE_ENV]: 'fcm.json' }, cwd: dir })).toEqual({ ok: true, path: file, account: ACCOUNT });
      expect(loadFirebaseServiceAccount({ env: {}, cwd: dir })).toEqual({ ok: false, reason: 'missing', path: path.join(dir, DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE) });
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it.each([
    ['missing', undefined],
    ['unreadable', Object.assign(new Error('EACCES: permission denied'), { code: 'EACCES' })],
    ['not-json', '{"private_key": "-----BEGIN PRIVATE KEY-----SECRETPART'],
    ['not-json', '"just a string"'],
    ['not-json', '[1,2]'],
    ['no-private-key', JSON.stringify({ ...ACCOUNT, private_key: undefined })],
    ['no-private-key', JSON.stringify({ ...ACCOUNT, private_key: 'not a key' })],
    ['no-private-key', JSON.stringify({ ...ACCOUNT, private_key: 42 })],
  ])('answers %s, never throws', (reason, content) => {
    const file = path.join(CWD, DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE);
    const r = reader(content === undefined ? {} : { [file]: content as string | Error });
    expect(loadFirebaseServiceAccount({ env: {}, cwd: CWD, readFile: r.readFile })).toEqual({ ok: false, reason, path: file });
  });
});

describe('describeFirebaseServiceAccountProblem', () => {
  it('names the path and the reason, and never any of the file', () => {
    const file = path.join(CWD, DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE);
    const r = reader({ [file]: '{"private_key": "-----BEGIN PRIVATE KEY-----SECRETPART' });
    const loaded = loadFirebaseServiceAccount({ env: {}, cwd: CWD, readFile: r.readFile });
    const text = describeFirebaseServiceAccountProblem(loaded);
    expect(text).toContain(file);
    expect(text).toContain('not valid JSON');
    expect(text).not.toMatch(/SECRETPART|BEGIN PRIVATE KEY/);
    expect(text).toContain(FIREBASE_SERVICE_ACCOUNT_FILE_ENV);
  });

  it.each([
    ['missing', 'no file'],
    ['unreadable', 'could not be read'],
    ['no-private-key', 'no private key'],
  ] as const)('%s reads as "%s"', (reason, words) => {
    expect(describeFirebaseServiceAccountProblem({ ok: false, reason, path: '/x/key.json' })).toContain(words);
  });

  it('is empty for a loaded account', () => {
    expect(describeFirebaseServiceAccountProblem({ ok: true, path: '/x/key.json', account: ACCOUNT })).toBe('');
  });
});
