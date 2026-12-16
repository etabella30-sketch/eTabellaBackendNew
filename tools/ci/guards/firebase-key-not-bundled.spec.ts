import * as fs from 'fs';
import * as path from 'path';

/*
 * FB1 (2026-12-16): a `require` or `import` of a JSON key file is resolved by webpack at build time, which copies the
 * whole file, private key included, into dist/apps/<app>/main.js. realtime-server and socket-app did that with the
 * Firebase service account (etabella-firebase.json). Keys are read at start-up instead
 * (libs/global/src/utility/firebase/firebase-service-account.ts). This check keeps it that way.
 */

const REPO = path.resolve(__dirname, '..', '..', '..');

function sourceFiles(dir: string, out: string[] = []): string[] {
  for (const entry of fs.readdirSync(path.join(REPO, dir), { withFileTypes: true })) {
    const file = `${dir}/${entry.name}`;
    if (entry.isDirectory()) {
      if (!['node_modules', 'assets', 'logs', 'out', 'dist'].includes(entry.name)) sourceFiles(file, out);
    } else if (/\.ts$/.test(entry.name) && !/\.spec\.ts$/.test(entry.name)) {
      out.push(file);
    }
  }
  return out;
}

/** A require/import whose target is a key-like JSON file (Firebase, service account, credentials). */
const BUNDLED_KEY_IMPORT =
  /(?:\brequire\s*\(|\bimport\s*\(|\bimport\b[^;'"]*\bfrom)\s*['"][^'"]*(?:firebase|service[-_]?account|credential)[^'"]*\.json['"]/i;

function offending(file: string): string[] {
  return fs.readFileSync(path.join(REPO, file), 'utf8').split(/\r?\n/)
    .map((line, i) => ({ line: line.trim(), n: i + 1 }))
    .filter(({ line }) => !line.startsWith('//') && !line.startsWith('*') && BUNDLED_KEY_IMPORT.test(line))
    .map(({ line, n }) => `${file}:${n}: ${line}`);
}

describe('no key file is bundled into a build (FB1)', () => {
  it('the pattern catches the forms that bundle a key, and not a plain file name', () => {
    for (const line of [
      "const serviceAccount = require('../../../../../etabella-firebase.json');",
      "import serviceAccount from '../../etabella-firebase.json';",
      "import * as key from './service-account.json';",
      "const key = await import('../credentials.json');",
    ]) expect(BUNDLED_KEY_IMPORT.test(line)).toBe(true);
    for (const line of [
      "export const DEFAULT_FIREBASE_SERVICE_ACCOUNT_FILE = 'etabella-firebase.json';",
      "const pkg = require('../package.json');",
      "import { x } from './firebase-service-account';",
    ]) expect(BUNDLED_KEY_IMPORT.test(line)).toBe(false);
  });

  it('no app or library source requires or imports a key file', () => {
    const files = [...sourceFiles('apps'), ...sourceFiles('libs')];
    expect(files.length).toBeGreaterThan(100);
    expect(files.flatMap(offending)).toEqual([]);
  });
});
