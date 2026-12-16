import * as fs from 'fs';
import * as path from 'path';

/*
 * FB1 (2026-12-16): the Firebase service-account key is read from disk when an app starts. It used to be pulled in
 * with `require('../../../../../etabella-firebase.json')`, which webpack resolves at build time: the whole key ended up
 * inside dist/apps/realtime-server/main.js and dist/apps/socket-app/main.js. tools/ci/guards/firebase-key-not-bundled
 * keeps that from coming back.
 *
 * Where the key is read from:
 *  - FIREBASE_SERVICE_ACCOUNT_FILE, when set (environment or the app's .env.<NODE_ENV>), relative to the working folder;
 *  - otherwise etabella-firebase.json in the working folder (local `nest start` runs from the repo root, where the
 *    git-ignored file is kept; on the server, the folder pm2 starts the app in).
 * Nothing here ever logs or returns the file's text, only its path and what was wrong with it.
 */

export const FIREBASE_SERVICE_ACCOUNT_FILE_ENV = 'FIREBASE_SERVICE_ACCOUNT_FILE';
export const DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE = 'etabella-firebase.json';

export type FirebaseServiceAccountProblem = 'missing' | 'unreadable' | 'not-json' | 'no-private-key';

/**
 * One flat shape, not an `ok: true | ok: false` union: this repo compiles without strictNullChecks, where TypeScript
 * does not narrow such a union. `account` is set when ok, `reason` when not.
 */
export interface FirebaseServiceAccountResult {
  readonly ok: boolean;
  /** The file read (or looked for), resolved against the working folder. */
  readonly path: string;
  readonly account?: Readonly<Record<string, unknown>>;
  readonly reason?: FirebaseServiceAccountProblem;
}

export interface FirebaseServiceAccountSource {
  readonly env?: Readonly<Record<string, string | undefined>>;
  readonly cwd?: string;
  /** Reads a file as text; throws as fs.readFileSync does (ENOENT for no file). */
  readonly readFile?: (file: string) => string;
}

const PRIVATE_KEY_MARK = '-----BEGIN PRIVATE KEY-----';

/** The service account to start Firebase with, or why there is none. Never throws. */
export function loadFirebaseServiceAccount(source: FirebaseServiceAccountSource = {}): FirebaseServiceAccountResult {
  const env = source.env ?? process.env;
  const cwd = source.cwd ?? process.cwd();
  const readFile = source.readFile ?? ((file: string) => fs.readFileSync(file, 'utf8'));
  const named = (env[FIREBASE_SERVICE_ACCOUNT_FILE_ENV] ?? '').trim();
  const file = path.resolve(cwd, named || DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE);

  let text: string;
  try {
    text = readFile(file);
  } catch (error) {
    const code = (error as { code?: unknown } | null)?.code;
    return { ok: false, path: file, reason: code === 'ENOENT' || code === 'ENOTDIR' ? 'missing' : 'unreadable' };
  }

  let account: unknown;
  try {
    account = JSON.parse(text);
  } catch {
    // JSON.parse's message can quote part of the text: it is dropped on purpose.
    return { ok: false, path: file, reason: 'not-json' };
  }
  if (!account || typeof account !== 'object' || Array.isArray(account)) return { ok: false, path: file, reason: 'not-json' };
  const key = (account as Record<string, unknown>).private_key;
  if (typeof key !== 'string' || !key.includes(PRIVATE_KEY_MARK)) return { ok: false, path: file, reason: 'no-private-key' };
  return { ok: true, path: file, account: account as Record<string, unknown> };
}

const PROBLEM_TEXT: Readonly<Record<FirebaseServiceAccountProblem, string>> = Object.freeze({
  'missing': 'there is no file',
  'unreadable': 'the file could not be read',
  'not-json': 'the file is not valid JSON',
  'no-private-key': 'the file has no private key',
});

/** A log line for a key that could not be used: the path and the reason, never the file's text. Empty when loaded. */
export function describeFirebaseServiceAccountProblem(result: FirebaseServiceAccountResult): string {
  if (result.ok) return '';
  return `Firebase key not loaded: ${PROBLEM_TEXT[result.reason] ?? 'the key could not be used'} at ${result.path} `
    + `(set ${FIREBASE_SERVICE_ACCOUNT_FILE_ENV} or put ${DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE} in the folder the app starts in).`;
}
