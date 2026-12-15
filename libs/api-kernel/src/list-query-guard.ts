/**
 * Guards for the list requests whose procedures build SQL by gluing request text between quotes (security finding V3,
 * permission audit 2026-12-08): et_bundledetail, et_bundledetail_search, et_navigate_factlist, and every procedure that
 * calls the shared filter_whereclause / filter_whereclause_2. Each function answers null when the request is safe to pass on, else a short reason that names
 * the field. They change nothing in the request.
 *
 * What each rule protects (the procedure text decides the rule, not taste):
 *  - cSorttype is glued in bare, as a keyword of ORDER BY: only ASC or DESC.
 *  - contentType is glued in between single quotes AND between double quotes (as a column name): letters only.
 *  - cSortby, searchName, cFiletype, cFType are glued in between single quotes: no character that can end the quote.
 *  - jFilter / jFTypes are turned back into text and glued in between single quotes; parts of the filter go in with
 *    no quotes at all: a join word (type 'C') must be AND or OR, task priority and timeline values must be whole numbers.
 *  - cSearch is NOT checked here: both procedures double its quotes themselves, and a search for O'Brien must work.
 *
 * Pure: no imports, so the venue box can load it (api-kernel purity rule).
 */

type Fields = Readonly<Record<string, unknown>>;

const WORD = /^[A-Za-z]{0,20}$/;
const SORT_DIRECTION = /^(ASC|DESC)$/i;
const FILE_TYPE = /^[A-Za-z0-9 ._+-]{0,20}$/;
const FACT_TYPE = /^[A-Za-z]{0,6}$/;
const FILTER_KEY = /^[A-Za-z_]{1,32}$/;
const FILTER_TEXT = /^[A-Za-z0-9 _.:+-]{0,64}$/;
const WHOLE_NUMBER = /^-?\d{1,6}$/;
const JOIN_WORD = /^(AND|OR)$/i;
/** Filter keys whose values the filter function glues in without quotes. */
const NUMBER_LISTS: ReadonlySet<string> = new Set(['jPriority', 'Timeline']);
/** Free search text: the one rule is that it cannot end the quote it is glued into (a backslash can, on an old server setting). */
const QUOTE_FREE = /^[^'\\]{0,300}$/;
/** The Advanced Search fields et_bundledetail_search takes (search 2026-12-15); it quotes every value itself. */
const SEARCH_FIELD_KEYS: ReadonlySet<string> = new Set(['cTab', 'cFilename', 'cExhibitno', 'cDesc', 'cAuthor']);
const MAX_SEARCH_FIELD = 200;
const ISO_DATE = /^(\d{4})-(\d{2})-(\d{2})$/;
const MAX_FREE_TEXT = 500;
const MAX_DEPTH = 8;
const MAX_VALUES = 5000;

function absent(value: unknown): boolean {
  return value === undefined || value === null;
}

/** A field that must be text matching `rule` when it is sent at all. */
function badText(fields: Fields, name: string, rule: RegExp): string | null {
  const value = fields[name];
  if (absent(value)) return null;
  return typeof value === 'string' && rule.test(value) ? null : `${name} is not valid`;
}

function isWholeNumber(value: unknown): boolean {
  if (typeof value === 'number') return Number.isInteger(value) && Math.abs(value) < 1_000_000;
  return typeof value === 'string' && WHOLE_NUMBER.test(value);
}

function safeLeaf(value: unknown): boolean {
  if (value === null || typeof value === 'boolean') return true;
  if (typeof value === 'number') return Number.isFinite(value);
  return typeof value === 'string' && FILTER_TEXT.test(value) && !value.includes('--');
}

const NO_KEYS: ReadonlySet<string> = new Set<string>();

/** True when every key and value of a parsed filter is safe; `budget.left` counts the values still allowed. */
function safeFilterNode(node: unknown, depth: number, budget: { left: number }, freeText: ReadonlySet<string> = NO_KEYS): boolean {
  if (--budget.left < 0 || depth > MAX_DEPTH) return false;
  if (Array.isArray(node)) return node.every((item) => safeFilterNode(item, depth + 1, budget));
  if (node === null || typeof node !== 'object') return safeLeaf(node);

  const entries = Object.entries(node as Record<string, unknown>);
  const record = node as Record<string, unknown>;
  if (record['type'] === 'C' && !(typeof record['value'] === 'string' && JOIN_WORD.test(record['value']))) return false;
  for (const [key, value] of entries) {
    if (!FILTER_KEY.test(key)) return false;
    if (depth === 0 && freeText.has(key)) {
      if (!(absent(value) || (typeof value === 'string' && value.length <= MAX_FREE_TEXT))) return false;
      continue;
    }
    if (NUMBER_LISTS.has(key)) {
      if (!Array.isArray(value) || value.length > MAX_VALUES || !value.every(isWholeNumber)) return false;
      budget.left -= value.length;
      if (budget.left < 0) return false;
      continue;
    }
    if (!safeFilterNode(value, depth + 1, budget)) return false;
  }
  return true;
}

/**
 * A filter field: JSON text (or an already parsed value) whose every part is safe. Empty text counts as absent.
 * `freeText` names top-level keys the procedure escapes itself (search text), which may hold any characters.
 */
function badFilter(fields: Fields, name: string, freeText: ReadonlySet<string> = NO_KEYS): string | null {
  const raw = fields[name];
  if (absent(raw) || raw === '') return null;
  let parsed: unknown = raw;
  if (typeof raw === 'string') {
    try {
      parsed = JSON.parse(raw);
    } catch {
      return `${name} is not valid`;
    }
  }
  if (parsed === null || typeof parsed !== 'object') return `${name} is not valid`;
  return safeFilterNode(parsed, 0, { left: MAX_VALUES }, freeText) ? null : `${name} is not valid`;
}

/**
 * The Advanced Search fields of et_bundledetail_search (cFields, search 2026-12-15): JSON text (or an already parsed
 * value) holding an object whose keys are the five field names and whose values are text. The procedure quotes every
 * value with quote_literal and takes only those five column names, so a value may hold any character; anything else
 * is refused. Empty text counts as absent.
 */
function badSearchFields(fields: Fields, name: string): string | null {
  const raw = fields[name];
  if (absent(raw) || raw === '') return null;
  let parsed: unknown = raw;
  if (typeof raw === 'string') {
    try {
      parsed = JSON.parse(raw);
    } catch {
      return `${name} is not valid`;
    }
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) return `${name} is not valid`;
  const fine = Object.entries(parsed as Record<string, unknown>).every(
    ([key, value]) => SEARCH_FIELD_KEYS.has(key) && typeof value === 'string' && value.length <= MAX_SEARCH_FIELD,
  );
  return fine ? null : `${name} is not valid`;
}

/** A calendar date YYYY-MM-DD that exists (2025-02-30 does not), when sent at all; empty text counts as absent. */
function badDate(fields: Fields, name: string): string | null {
  const value = fields[name];
  if (absent(value) || value === '') return null;
  const match = typeof value === 'string' ? ISO_DATE.exec(value) : null;
  if (!match) return `${name} is not valid`;
  const [year, month, day] = [Number(match[1]), Number(match[2]), Number(match[3])];
  const date = new Date(Date.UTC(year, month - 1, day));
  const real = date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day;
  return real ? null : `${name} is not valid`;
}

function firstReason(reasons: ReadonlyArray<string | null>): string | null {
  return reasons.find((reason) => reason !== null) ?? null;
}

/** `GET bundles/bundledetail` and `GET bundles/bundledetail-search`. */
export function unsafeDocumentListQuery(fields: Fields): string | null {
  return firstReason([
    badText(fields, 'cSorttype', SORT_DIRECTION),
    badText(fields, 'cSortby', WORD),
    badText(fields, 'contentType', WORD),
    badText(fields, 'searchName', WORD),
    badText(fields, 'cFiletype', FILE_TYPE),
    badFilter(fields, 'jFTypes'),
    badFilter(fields, 'jFilter'),
    badSearchFields(fields, 'cFields'),
    badDate(fields, 'dFrom'),
    badDate(fields, 'dTo'),
  ]);
}

/** `navigation/factlist` and the marknav fact list (et_navigate_factlist). */
export function unsafeFactListQuery(fields: Fields): string | null {
  return firstReason([
    badText(fields, 'cFType', FACT_TYPE),
    badFilter(fields, 'jFilter'),
  ]);
}

/**
 * Every other list whose procedure hands `jFilter` to filter_whereclause / filter_whereclause_2: the Mark Navigator
 * lists (fact links, document links, web links, facts by company, all), the Workspace lists and the side panel task lists.
 */
export function unsafeFilteredListQuery(fields: Fields): string | null {
  return unsafeFactListQuery(fields);
}

/** `sidenav/file/contacts` (et_sidenav_filecontacts_list): its search text goes into the SQL with no escaping at all. */
export function unsafeContactListQuery(fields: Fields): string | null {
  return firstReason([
    badText(fields, 'cSearch', QUOTE_FREE),
    badFilter(fields, 'jFilter'),
  ]);
}

const ESCAPED_SEARCH: ReadonlySet<string> = new Set(['cSearch']);

/**
 * `bundles/searchedbundles` and `bundles/bundletypes` (et_admin_searched_bundles, et_admin_bundles_filetypes): the filter
 * is an object that also carries the search text, which both procedures escape themselves.
 */
export function unsafeDocumentSearchQuery(fields: Fields): string | null {
  return firstReason([
    badText(fields, 'contentType', WORD),
    badText(fields, 'searchName', WORD),
    badFilter(fields, 'jFTypes'),
    badFilter(fields, 'jFilter', ESCAPED_SEARCH),
  ]);
}
