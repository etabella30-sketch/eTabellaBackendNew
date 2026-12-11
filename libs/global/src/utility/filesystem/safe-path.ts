import * as path from 'path';

/**
 * Turns a client-supplied relative path into an absolute path under `baseDir`, or null when it
 * would leave `baseDir`. Refused: non-strings, empty input, NUL bytes, absolute paths (POSIX or
 * Windows, even if they point inside the base), any `..` segment that climbs above the base
 * (either separator, on every platform), and the base folder itself.
 *
 * Same rule as realtime-server's and upload's local copies, plus the absolute-path and
 * backslash-segment refusals; callers answer a null with a generic 4xx and must not echo the path.
 */
export function resolveInside(baseDir: unknown, userPath: unknown): string | null {
  if (typeof baseDir !== 'string' || typeof userPath !== 'string') return null;
  if (!baseDir || !userPath || baseDir.includes('\0') || userPath.includes('\0')) return null;
  if (path.posix.isAbsolute(userPath) || path.win32.isAbsolute(userPath)) return null;

  // Treat '\' as a separator on every platform, so '..\x' is refused on Linux as well.
  const normalised = userPath.replace(/\\/g, '/');
  const base = path.resolve(baseDir);
  const target = path.resolve(base, normalised);
  const rel = path.relative(base, target);
  if (!rel || rel === '..' || rel.startsWith('..' + path.sep) || path.isAbsolute(rel)) return null;
  return target;
}
