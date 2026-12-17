import * as os from 'os';
import * as path from 'path';
import { resolveInside } from './safe-path';

describe('resolveInside', () => {
  const base = path.join(os.tmpdir(), 'safe-path-base');
  const inBase = (...p: string[]) => path.resolve(base, ...p);

  it('accepts a plain file name', () => {
    expect(resolveInside(base, 'report.xlsx')).toBe(inBase('report.xlsx'));
  });

  it('accepts a nested file (the real doc/case<id>/<name> shape)', () => {
    expect(resolveInside(base, 'doc/case550e8400-e29b-41d4-a716-446655440000/Batch 1.xlsx'))
      .toBe(inBase('doc', 'case550e8400-e29b-41d4-a716-446655440000', 'Batch 1.xlsx'));
  });

  it('accepts a base given with a trailing separator (ASSETS is "./assets/")', () => {
    expect(resolveInside(base + path.sep, 'doc/a.xlsx')).toBe(inBase('doc', 'a.xlsx'));
  });

  it('accepts a ".." that stays inside the base', () => {
    expect(resolveInside(base, 'doc/x/../a.xlsx')).toBe(inBase('doc', 'a.xlsx'));
  });

  it.each([
    ['../x'],
    ['..'],
    ['..\\x'],
    ['a/../../x'],
    ['doc\\..\\..\\x'],
    [decodeURIComponent('%2e%2e%2fx')],
    [decodeURIComponent('%2e%2e/%2e%2e/etc/passwd')],
  ])('refuses traversal %p', (p) => {
    expect(resolveInside(base, p)).toBeNull();
  });

  it.each([
    ['/etc/passwd'],
    ['C:\\Windows\\win.ini'],
    ['C:/Windows/win.ini'],
    ['\\\\server\\share\\x'],
  ])('refuses an absolute path %p', (p) => {
    expect(resolveInside(base, p)).toBeNull();
  });

  it('refuses an absolute path even when it points inside the base', () => {
    expect(resolveInside(base, inBase('a.xlsx'))).toBeNull();
  });

  it('refuses a NUL byte', () => {
    expect(resolveInside(base, 'a.xlsx\0.png')).toBeNull();
  });

  it.each([[''], ['.'], ['./'], ['doc/..']])('refuses a path that is the base itself %p', (p) => {
    expect(resolveInside(base, p)).toBeNull();
  });

  it.each([[undefined], [null], [123], [{}], [['a']]])('refuses a non-string %p', (p) => {
    expect(resolveInside(base, p)).toBeNull();
  });

  it('refuses when the base is missing or empty', () => {
    expect(resolveInside(undefined, 'a.xlsx')).toBeNull();
    expect(resolveInside('', 'a.xlsx')).toBeNull();
  });

  it('treats a literal (undecoded) %2e%2e as an ordinary name inside the base', () => {
    expect(resolveInside(base, '%2e%2e/x')).toBe(inBase('%2e%2e', 'x'));
  });
});
