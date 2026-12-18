import { json, RequestHandler } from 'express';

/**
 * POST upload/load-file (load file rows, upload redesign 2026-12-17) carries up to 5,000 rows, more than the app's
 * default 100 kB JSON body. main.ts mounts this parser on that path only, before the app's own parsers: every other route
 * keeps its limit. Its name is not body-parser's `jsonParser`, so Nest still installs the app's own JSON parser (it skips
 * a parser whose name it finds already mounted).
 */
export const LOAD_FILE_PATH = '/upload/load-file';
export const LOAD_FILE_BODY_LIMIT = '16mb';

export function loadFileBodyParser(): RequestHandler {
  const parse = json({ limit: LOAD_FILE_BODY_LIMIT });
  return function loadFileJsonBody(req, res, next) {
    parse(req, res, next);
  };
}
