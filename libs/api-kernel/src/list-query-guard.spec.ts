import { unsafeContactListQuery, unsafeDocumentListQuery, unsafeDocumentSearchQuery, unsafeFactListQuery, unsafeFilteredListQuery } from './list-query-guard';

/**
 * Security finding V3 (permission audit 2026-12-08): et_bundledetail, et_bundledetail_search and et_navigate_factlist
 * build SQL by gluing request text between quotes. These checks refuse, before the procedure is called, any value that
 * could leave the place it is glued into.
 */
describe('unsafeDocumentListQuery (bundledetail / bundledetail-search)', () => {
  const ok = { nSectionid: 's', pageNumber: 1, cSearch: "O'Brien", cFiletype: 'ALL', cSortby: 'cTab', cSorttype: 'ASC' };

  it('passes what the 3.0 screens send', () => {
    expect(unsafeDocumentListQuery(ok)).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, contentType: 'All', searchName: 'C' })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, contentType: 'cExhibitno', searchName: 'C', cFiletype: 'PDF' })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, contentType: 'cFilename', cSorttype: 'desc', cSortby: 'dIntrestDt' })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, jFilter: JSON.stringify([{ name: 'TYPE', type: 'V', value: ['PDF', 'DOCX'] }]) })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, jFilter: JSON.stringify({ cLocation: 'T', nBundleid: 'b111023e-078c-47f4-bbf8-3a07ae037e10' }) })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, jFTypes: JSON.stringify(['PDF', 'tar.gz', 'Other']) })).toBeNull();
  });

  it('passes a request that leaves the optional fields out', () => {
    expect(unsafeDocumentListQuery({ nSectionid: 's', pageNumber: 1 })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, jFilter: '', jFTypes: '' })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, contentType: 'undefined' })).toBeNull();
  });

  it('passes a full filter set: claims by id, a date range, AND / OR joins, a task filter', () => {
    const jFilter = JSON.stringify({
      jFTypes: ['PDF'], jIssues: ['b111023e-078c-47f4-bbf8-3a07ae037e10'], jImpact: [1, 2], jRelevance: [3], jMarkup: ['F', 'D'],
      cLocation: 'A', searchedBundles: [],
      fileFilter: [
        { name: 'CLAIM', type: 'V', value: ['b111023e-078c-47f4-bbf8-3a07ae037e10'] },
        { name: 'CLAIM', type: 'C', value: 'AND' },
        { name: 'DATE', type: 'V', value: { startDt: '2026-12-01T00:00:00.000Z', endDt: '2026-12-08 23:59:59' } },
        { name: 'DATE', type: 'C', value: 'or' },
        { name: 'TASK', type: 'V', value: { jPriority: [1, 2], jProgress: ['C', 'P'], Timeline: [0, 7, -1] } },
      ],
    });
    expect(unsafeDocumentListQuery({ ...ok, jFilter })).toBeNull();
  });

  it.each([
    ['cSorttype', 'ASC,(select 1)'],
    ['cSorttype', 'ASC; drop table x'],
    ['cSorttype', 'sideways'],
    ['cSortby', "cTab' WHEN 'x' THEN (select 1) END --"],
    ['cSortby', 'cTab"'],
    ['cFiletype', "'||(select version())||'"],
    ['cFiletype', "PDF'"],
    ['contentType', 'cTab", (select 1), "x'],
    ['contentType', "All'"],
    ['searchName', "S' then true else (select 1) end --"],
  ])('refuses %s = %s', (field, value) => {
    expect(unsafeDocumentListQuery({ ...ok, [field]: value })).toContain(field);
  });

  it.each(['cSorttype', 'cSortby', 'cFiletype', 'contentType', 'searchName'])('refuses %s that is not text (an array or object from a repeated query key)', (field) => {
    expect(unsafeDocumentListQuery({ ...ok, [field]: ['ASC', 'x'] })).toContain(field);
    expect(unsafeDocumentListQuery({ ...ok, [field]: { a: 1 } })).toContain(field);
  });

  it('refuses a filter that is not JSON', () => {
    expect(unsafeDocumentListQuery({ ...ok, jFilter: '[{"name":' })).toContain('jFilter');
    expect(unsafeDocumentListQuery({ ...ok, jFTypes: "['PDF']" })).toContain('jFTypes');
  });

  it.each([
    ['a quote in a value', { jFTypes: ["PDF'"] }],
    ['a quote in a nested value', { fileFilter: [{ name: 'CLAIM', type: 'V', value: ["x') or true --"] }] }],
    ['a quote in a key', { "a'b": 1 }],
    ['raw SQL as a join word', { fileFilter: [{ name: 'CLAIM', type: 'C', value: 'OR true OR' }] }],
    ['a join word hidden in an object', { fileFilter: [{ name: 'DATE', type: 'C', value: { x: 'AND' } }] }],
    ['text where a task priority number belongs', { fileFilter: [{ name: 'TASK', type: 'V', value: { jPriority: ['1) or (1=1'], jProgress: [], Timeline: [] } }] }],
    ['a word where a task priority number belongs', { fileFilter: [{ name: 'TASK', type: 'V', value: { jPriority: ['1 OR 1'], jProgress: [], Timeline: [] } }] }],
    ['text where a timeline number belongs', { fileFilter: [{ name: 'TASK', type: 'V', value: { jPriority: [], jProgress: [], Timeline: ['0 or true'] } }] }],
    ['a priority list sent as text', { fileFilter: [{ name: 'TASK', type: 'V', value: { jPriority: '[1) or (1=1]', jProgress: [], Timeline: [] } }] }],
    ['brackets in a value', { cLocation: 'T) or (true' }],
    ['a semicolon in a value', { jMarkup: ['F; select 1'] }],
    ['a comment marker in a value', { jMarkup: ['F--'] }],
    ['a very long value', { jMarkup: ['a'.repeat(65)] }],
  ])('refuses a filter with %s', (_what, filter) => {
    expect(unsafeDocumentListQuery({ ...ok, jFilter: JSON.stringify(filter) })).toContain('jFilter');
  });

  it('refuses a filter nested deeper than any screen sends, and one with too many values', () => {
    let deep: unknown = 'x';
    for (let i = 0; i < 12; i++) deep = [deep];
    expect(unsafeDocumentListQuery({ ...ok, jFilter: JSON.stringify({ a: deep }) })).toContain('jFilter');
    expect(unsafeDocumentListQuery({ ...ok, jFilter: JSON.stringify({ jIssues: Array.from({ length: 5001 }, () => 1) }) })).toContain('jFilter');
  });

  it('checks a filter that arrives already parsed the same way', () => {
    expect(unsafeDocumentListQuery({ ...ok, jFilter: { jFTypes: ["PDF'"] } })).toContain('jFilter');
    expect(unsafeDocumentListQuery({ ...ok, jFilter: { jFTypes: ['PDF'] } })).toBeNull();
  });

  it('leaves the search text alone: the procedures escape it themselves', () => {
    expect(unsafeDocumentListQuery({ ...ok, cSearch: "it's (a) test; -- ok" })).toBeNull();
  });

  // Search 2026-12-15: the Advanced Search fields and the date range reach et_bundledetail_search as cFields, dFrom and
  // dTo. The procedure quotes every field value itself (quote_literal) and takes only five column names, so any
  // characters pass in a value, but only those five keys, text values and real dates pass at all.
  it('passes the Advanced Search fields with any characters in their values, and a date range', () => {
    const cFields = JSON.stringify({ cTab: 'A3', cFilename: "Tribunal's order, (no. 2)", cExhibitno: 'C-228', cDesc: '50% -- ok', cAuthor: '' });
    expect(unsafeDocumentListQuery({ ...ok, cFields })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, cFields: { cTab: 'A3' } })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, cFields: '', dFrom: '', dTo: '' })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, dFrom: '2015-01-01', dTo: '2016-12-31' })).toBeNull();
    expect(unsafeDocumentListQuery({ ...ok, dFrom: '2024-02-29' })).toBeNull();
  });

  it.each([
    ['not JSON', '{"cTab":'],
    ['a list', JSON.stringify(['A3'])],
    ['plain text', JSON.stringify('A3')],
    ['a key that is not a field', JSON.stringify({ nBundleid: 'x' })],
    ['a column name with a quote', JSON.stringify({ 'cTab" or true --': 'x' })],
    ['a number value', JSON.stringify({ cTab: 3 })],
    ['an object value', JSON.stringify({ cTab: { a: 'b' } })],
    ['a very long value', JSON.stringify({ cDesc: 'a'.repeat(201) })],
  ])('refuses Advanced Search fields that are %s', (_what, cFields) => {
    expect(unsafeDocumentListQuery({ ...ok, cFields })).toContain('cFields');
  });

  it.each(['2025-02-30', '2025-13-01', '15/12/2026', '2026-12-15T00:00:00Z', "2025-01-01'; drop table x", '20250101'])('refuses a date that is not a real YYYY-MM-DD: %s', (date) => {
    expect(unsafeDocumentListQuery({ ...ok, dFrom: date })).toContain('dFrom');
    expect(unsafeDocumentListQuery({ ...ok, dTo: date })).toContain('dTo');
  });

  it('refuses a date that is not text', () => {
    expect(unsafeDocumentListQuery({ ...ok, dFrom: ['2025-01-01', 'x'] })).toContain('dFrom');
  });
});

describe('unsafeFactListQuery (navigation/factlist, marknav)', () => {
  const ok = { nBundledetailid: 'b111023e-078c-47f4-bbf8-3a07ae037e10', cSorttype: 'H', cSortby: 'D', nPageNumber: 1 };

  it('passes what the screens send', () => {
    expect(unsafeFactListQuery(ok)).toBeNull();
    expect(unsafeFactListQuery({ ...ok, cFType: 'QF' })).toBeNull();
    expect(unsafeFactListQuery({ ...ok, cFType: '' })).toBeNull();
    expect(unsafeFactListQuery({ ...ok, jFilter: JSON.stringify([{ name: 'CLAIM', type: 'V', value: ['b111023e-078c-47f4-bbf8-3a07ae037e10'] }]) })).toBeNull();
  });

  it.each([
    ["QF' or 'a'='a"],
    ["F' or f.\"nUserid\" is not null --"],
    ['QF;'],
    ['a very long fact type'],
  ])('refuses cFType = %s', (value) => {
    expect(unsafeFactListQuery({ ...ok, cFType: value })).toContain('cFType');
  });

  it('refuses a fact type that is not text', () => {
    expect(unsafeFactListQuery({ ...ok, cFType: ['QF'] })).toContain('cFType');
  });

  it('refuses an unsafe filter and a filter that is not JSON', () => {
    expect(unsafeFactListQuery({ ...ok, jFilter: JSON.stringify([{ name: 'CLAIM', type: 'C', value: 'OR true OR' }]) })).toContain('jFilter');
    expect(unsafeFactListQuery({ ...ok, jFilter: 'nope' })).toContain('jFilter');
  });
});

describe('unsafeFilteredListQuery (every other list that hands jFilter to the filter builder)', () => {
  const ok = { nCaseid: 'b111023e-078c-47f4-bbf8-3a07ae037e10', cSorttype: 'H', cSortby: 'desc', nPageNumber: 1 };

  it('passes what the screens send', () => {
    expect(unsafeFilteredListQuery(ok)).toBeNull();
    expect(unsafeFilteredListQuery({ ...ok, jFilter: '[]' })).toBeNull();
    expect(unsafeFilteredListQuery({ ...ok, cFacttype: 'ALL', nContactid: 'null', jFilter: JSON.stringify([]) })).toBeNull();
    expect(unsafeFilteredListQuery({ ...ok, jFilter: JSON.stringify([{ name: 'CONTACT', type: 'V', value: ['b111023e-078c-47f4-bbf8-3a07ae037e10'] }, { name: 'CONTACT', type: 'C', value: 'AND' }]) })).toBeNull();
  });

  it.each([
    ['a quote in a value', [{ name: 'CONTACT', type: 'V', value: ["x') or true --"] }]],
    ['raw SQL as a join word', [{ name: 'CONTACT', type: 'C', value: 'OR true OR' }]],
    ['brackets in a value', [{ name: 'IMPACT', type: 'V', value: ['1) or (1=1'] }]],
  ])('refuses a filter with %s', (_what, filter) => {
    expect(unsafeFilteredListQuery({ ...ok, jFilter: JSON.stringify(filter) })).toContain('jFilter');
  });

  it('refuses a filter that is not JSON', () => {
    expect(unsafeFilteredListQuery({ ...ok, jFilter: 'nope' })).toContain('jFilter');
  });
});

describe('unsafeContactListQuery (sidenav/file/contacts: search text is glued in with no escaping)', () => {
  const ok = { nCaseid: 'b111023e-078c-47f4-bbf8-3a07ae037e10', jFilter: '[]' };

  it('passes ordinary search text, also with spaces, dots, an @ and a percent sign', () => {
    expect(unsafeContactListQuery(ok)).toBeNull();
    expect(unsafeContactListQuery({ ...ok, cSearch: '' })).toBeNull();
    expect(unsafeContactListQuery({ ...ok, cSearch: 'Anna Smith (QC) anna.smith@example.com 50%' })).toBeNull();
  });

  it.each([
    ["x%' or true --"],
    ["O'Brien"],
    ['back\\slash'],
    ['a'.repeat(301)],
  ])('refuses cSearch = %s', (value) => {
    expect(unsafeContactListQuery({ ...ok, cSearch: value })).toContain('cSearch');
  });

  it('refuses search text that is not text, and an unsafe filter', () => {
    expect(unsafeContactListQuery({ ...ok, cSearch: ['a'] })).toContain('cSearch');
    expect(unsafeContactListQuery({ ...ok, jFilter: JSON.stringify([{ name: 'CONTACT', type: 'C', value: 'OR true OR' }]) })).toContain('jFilter');
  });
});

describe('unsafeDocumentSearchQuery (bundles/searchedbundles, bundles/bundletypes)', () => {
  const ok = { nSectionid: 's', nCaseid: 'c', contentType: 'All', searchName: 'C' };
  const filter = (extra: Record<string, unknown> = {}) => JSON.stringify({ cWithin: 'M', cMatchCase: 'C', cSearch: 'SBJV', cLocation: 'T', jFTypes: ['PDF'], fileFilter: [], ...extra });

  it('passes the search filter the screens send', () => {
    expect(unsafeDocumentSearchQuery(ok)).toBeNull();
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: filter() })).toBeNull();
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: '[]' })).toBeNull();
  });

  it('lets the search text inside the filter hold any characters: both procedures escape it', () => {
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: filter({ cSearch: "O'Brien (draft); v2 -- final, 100%" }) })).toBeNull();
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: filter({ cSearch: null }) })).toBeNull();
  });

  it('still refuses search text that is not text or is very long, and free text under any other key', () => {
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: filter({ cSearch: ["x'"] }) })).toContain('jFilter');
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: filter({ cSearch: 'a'.repeat(501) }) })).toContain('jFilter');
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: filter({ cMatchCase: "C' or true --" }) })).toContain('jFilter');
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: filter({ cLocation: "T'" }) })).toContain('jFilter');
    expect(unsafeDocumentSearchQuery({ ...ok, jFilter: filter({ fileFilter: [{ cSearch: "x'" }] }) })).toContain('jFilter');
  });

  it.each([
    ['contentType', 'cTab", (select 1), "x'],
    ['searchName', "S' then true else (select 1) end --"],
  ])('refuses %s = %s', (field, value) => {
    expect(unsafeDocumentSearchQuery({ ...ok, [field]: value })).toContain(field);
  });

  it('the document list check does not get the search-text exemption', () => {
    expect(unsafeDocumentListQuery({ nSectionid: 's', jFilter: JSON.stringify({ cSearch: "x'" }) })).toContain('jFilter');
  });
});
