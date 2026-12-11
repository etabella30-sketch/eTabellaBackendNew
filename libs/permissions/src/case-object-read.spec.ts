import {
  CASE_OBJECTS_ACCESS_SQL,
  CASE_OBJECTS_MAX_READ_IDS,
  jsonIdList,
  pgArrayIdList,
} from './case-object-change';

/*
 * Task 20: the read routes name documents, folders, DocLinks, facts, web links and batch logs by id, as JSON text
 * (individual/tabinfo, assign/file_metadata, weblink/getweblinklist) or as a Postgres array literal
 * (export/getfiledata). These are the object kinds and the list parsers their gates use.
 */

const X = '11111111-1111-4111-8111-111111111111';
const Y = '22222222-2222-4222-8222-222222222222';
const NIL = '00000000-0000-0000-0000-000000000000';

describe('case-object-change, Task 20 read kinds', () => {
  it('resolves each new kind through the table its case is stored in', () => {
    expect(CASE_OBJECTS_ACCESS_SQL.document).toContain('FROM "BundleDetail" b LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."nBundleid"');
    expect(CASE_OBJECTS_ACCESS_SQL.document).toContain('JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(b."nSectionid", bm."nSectionid")');
    expect(CASE_OBJECTS_ACCESS_SQL.document).toContain('WHERE b."nBundledetailid" = i.id');
    expect(CASE_OBJECTS_ACCESS_SQL.folder).toContain('FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundleid" = i.id');
    expect(CASE_OBJECTS_ACCESS_SQL.docLink).toContain('FROM "DocMaster" d WHERE d."nDocid" = i.id');
    expect(CASE_OBJECTS_ACCESS_SQL.fact).toContain('FROM "FactMaster" f WHERE f."nFSid" = i.id');
    expect(CASE_OBJECTS_ACCESS_SQL.webLink).toContain('FROM "WebMaster" w WHERE w."nWebid" = i.id');
    expect(CASE_OBJECTS_ACCESS_SQL.batchLog).toContain('FROM "Batchlog" b WHERE b."nBlogid" = i.id');
  });
});

describe('jsonIdList: a JSON text list of object ids, as jsonb reads it', () => {
  it('reads a JSON array of ids, lower-cased and de-duplicated; an empty array is no ids', () => {
    expect(jsonIdList(JSON.stringify([X, Y.toUpperCase(), X]))).toEqual([X, Y]);
    expect(jsonIdList('[]')).toEqual([]);
    expect(jsonIdList(` [ "${X}" ] `)).toEqual([X]);
  });

  it('reads one JSON string only when the route allows it (tabinfo: jsonb "x" @> "x")', () => {
    expect(jsonIdList(JSON.stringify(X), true)).toEqual([X]);
    expect(jsonIdList(JSON.stringify(X))).toBeNull();
  });

  it('is null (malformed) for anything else, without guessing', () => {
    for (const bad of [
      undefined, null, '', 'not json', X, `{"a":"${X}"}`, '1', 'true', '[1,2]', `[["${X}"]]`, `["${X}", null]`,
      `["${X}", "abc"]`, `["${NIL}"]`, `[{"nBundledetailid":"${X}"}]`, `["${X.replace(/-/g, '')}"]`, `["{${X}}"]`,
      [X], { 0: X }, 5,
    ]) {
      expect({ bad, ids: jsonIdList(bad as any, true) }).toEqual({ bad, ids: null });
    }
  });

  it('refuses more than CASE_OBJECTS_MAX_READ_IDS distinct ids', () => {
    const many = (n: number) => Array.from({ length: n }, (_, i) => `${String(i).padStart(8, '0')}-1111-4111-8111-111111111111`);
    expect(jsonIdList(JSON.stringify(many(CASE_OBJECTS_MAX_READ_IDS)))?.length).toBe(CASE_OBJECTS_MAX_READ_IDS);
    expect(jsonIdList(JSON.stringify(many(CASE_OBJECTS_MAX_READ_IDS + 1)))).toBeNull();
  });
});

describe('pgArrayIdList: a Postgres array literal of object ids, as ::uuid[] reads it', () => {
  it('reads {a,b} with optional double quotes and spaces, lower-cased and de-duplicated', () => {
    expect(pgArrayIdList(`{${X},${Y}}`)).toEqual([X, Y]);
    expect(pgArrayIdList(`{ "${X.toUpperCase()}" , ${X} }`)).toEqual([X]);
  });

  it('absent, empty (the SP\'s NULLIF) and {} name no ids', () => {
    for (const none of [undefined, null, '', '{}', ' { } ']) expect({ none, ids: pgArrayIdList(none) }).toEqual({ none, ids: [] });
  });

  it('is null (malformed) for anything else', () => {
    for (const bad of [
      X, `[${X}]`, `{${X}`, `${X}}`, `{{${X}},{${Y}}}`, `{NULL}`, `{${X},NULL}`, `{${X},}`, `{,${X}}`, `{abc}`, `{${NIL}}`,
      `{"${X}}`, `{${X.replace(/-/g, '')}}`, `{${X}}x`, [X], 5, {},
    ]) {
      expect({ bad, ids: pgArrayIdList(bad as any) }).toEqual({ bad, ids: null });
    }
  });
});
