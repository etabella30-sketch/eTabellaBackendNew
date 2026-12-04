import * as path from 'path';

/** Longest cPath GET caseactivity/download reads (the DTO's @MaxLength says the same). */
export const CASE_ACTIVITY_DOWNLOAD_MAX = 200;

/**
 * The one shape DownloadexcelService.generateExcel writes and GET caseactivity/downlaodscan_paginate hands out:
 * `doc/case<nCaseid>/Pagination_<epoch ms>.xlsx`, the whole string. Forward slashes only, the case id in canonical
 * 8-4-4-4-12 hex form (either letter case), 1 to 17 digits. Nothing else can match: no backslash, no `.` or `..`
 * segment, no leading slash or drive letter, no %-encoding, no control character, no whitespace, no extra segment.
 */
const EXPORT_PATH_RE = /^doc\/case([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\/Pagination_([0-9]{1,17})\.xlsx$/;

/** The only download this route serves: an Excel file this module wrote for one case. */
export function parseCaseActivityDownload(cPath: unknown): { nCaseid: string; fileName: string; relPath: string } | null {
  if (typeof cPath !== 'string' || cPath.length === 0 || cPath.length > CASE_ACTIVITY_DOWNLOAD_MAX) return null;
  const m = EXPORT_PATH_RE.exec(cPath);
  if (!m) return null;
  const fileName = `Pagination_${m[2]}.xlsx`;
  // Rebuilt from the matched parts, never the raw input. The folder keeps the id's letter case as written: the
  // producer names it from the request's nCaseid, and a case-sensitive file system would not find it otherwise.
  return { nCaseid: m[1].toLowerCase(), fileName, relPath: `doc/case${m[1]}/${fileName}` };
}

/**
 * The absolute path of `relPath` under `assets` (path.resolve), or null when it is not strictly inside that folder:
 * a parent, ASSETS itself, a sibling whose name starts like ASSETS, an absolute path elsewhere, or no ASSETS at all.
 * No file system access.
 */
export function resolveInsideAssets(assets: unknown, relPath: string): string | null {
  if (typeof assets !== 'string' || assets === '' || typeof relPath !== 'string') return null;
  const root = path.resolve(assets);
  const full = path.resolve(root, relPath);
  const prefix = root.endsWith(path.sep) ? root : root + path.sep;
  return full.length > prefix.length && full.startsWith(prefix) ? full : null;
}
