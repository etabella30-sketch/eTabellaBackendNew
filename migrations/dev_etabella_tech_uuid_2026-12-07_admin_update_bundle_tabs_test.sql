-- Test for dev_etabella_tech_uuid_2026-12-07_admin_update_bundle_tabs.sql.
-- THROWAWAY DATABASE ONLY: it creates its own minimal tables. Never run it against a shared or live database.
--
--   psql -v ON_ERROR_STOP=1 -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-07_admin_update_bundle_tabs.sql -f <this file>
--
-- Table shapes = the columns the function reads or writes. Every check raises on failure; the last line printed is
-- "ALL CHECKS PASSED".

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"    ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"  ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE "BundleDetail"  ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid, "cTab" varchar(50), "cStatus" text);
CREATE TABLE "Batchlog" ("nBlogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "cFilename" text, "cColumn" text,
  "dCreateDt" timestamp DEFAULT now(), "cStatus" varchar DEFAULT 'P', "dUpdateDt" timestamp, "cBundleids" uuid[],
  "nCaseid" uuid, "nSectionid" uuid, "nCreateId" uuid, "nUpdateid" uuid);
CREATE TABLE "BatchlogDetail" ("nBLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), column_name text, old_value text,
  new_value text, change_time timestamp DEFAULT CURRENT_TIMESTAMP, "isChange" boolean DEFAULT false, "nBlogid" uuid,
  "nBundledetailid" uuid);

-- users: 1 super admin, 2 case admin of case A, 3 ordinary member of A, 4 case admin of A but inactive
INSERT INTO "UserMaster" VALUES ('00000000-0000-0000-0000-000000000001', true), ('00000000-0000-0000-0000-000000000002', false),
  ('00000000-0000-0000-0000-000000000003', false), ('00000000-0000-0000-0000-000000000004', false);
INSERT INTO "TeamRelation" VALUES
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000002', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000003', '11111111-1111-1111-1111-111111111111', 'A'),
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000004', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'D');
-- folders: a1 in case A, b1 in case B
INSERT INTO "SectionMaster" VALUES ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000ca'),
  ('00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000000cb');
-- documents: d1..d3 in a1 (d3 inside sub-folder f1), d4 deleted in a1, d5 in b1
INSERT INTO "BundleDetail" VALUES
  ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000a1', NULL, 'A1', 'C'),
  ('00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000a1', NULL, '', 'C'),
  ('00000000-0000-0000-0000-0000000000d3', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000f1', NULL, 'C'),
  ('00000000-0000-0000-0000-0000000000d4', '00000000-0000-0000-0000-0000000000a1', NULL, 'OLD', 'D'),
  ('00000000-0000-0000-0000-0000000000d5', '00000000-0000-0000-0000-0000000000b1', NULL, 'B1', 'C');

\i :after

-- Calls the function and returns its row as jsonb.
CREATE FUNCTION t_call(params jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor; r record;
BEGIN
  cur := public.et_admin_update_bundle_tabs(params::json, 'c');
  FETCH cur INTO r; CLOSE cur;
  RETURN to_jsonb(r);
END $$;
CREATE FUNCTION t_req(usr text, tabs jsonb, sec text DEFAULT 'a1', cas text DEFAULT 'ca') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('nMasterid', '00000000-0000-0000-0000-00000000000' || usr,
    'nCaseid', '00000000-0000-0000-0000-0000000000' || cas, 'nSectionid', '00000000-0000-0000-0000-0000000000' || sec,
    'jTabs', tabs::text)  -- as coreapi sends it: the array as a JSON string
$$;
CREATE FUNCTION t_tabs() RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(right("nBundledetailid"::text, 2) || '=' || COALESCE("cTab", '∅'), ' ' ORDER BY "nBundledetailid") FROM "BundleDetail" $$;
CREATE FUNCTION t_expect(got jsonb, msg int, value_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF (got ->> 'msg')::int <> msg OR (got ->> 'value') NOT LIKE value_like THEN
    RAISE EXCEPTION 'expected msg % / "%", got %', msg, value_like, got;
  END IF;
END $$;
CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF; END $$;

DO $$
DECLARE before text := t_tabs(); r jsonb;
  d1 text := '00000000-0000-0000-0000-0000000000d1'; d2 text := '00000000-0000-0000-0000-0000000000d2';
  d3 text := '00000000-0000-0000-0000-0000000000d3'; d4 text := '00000000-0000-0000-0000-0000000000d4';
  d5 text := '00000000-0000-0000-0000-0000000000d5';
BEGIN
  -- Refusals: nothing changes, nothing is logged.
  PERFORM t_expect(t_call(t_req('3', jsonb_build_array(jsonb_build_object('nBundledetailid', d1, 'cTab', 'X')))), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call(t_req('4', jsonb_build_array(jsonb_build_object('nBundledetailid', d1, 'cTab', 'X')))), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(jsonb_build_object('nBundledetailid', d5, 'cTab', 'X')), 'b1', 'cb')), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(jsonb_build_object('nBundledetailid', d5, 'cTab', 'X')), 'b1')), -1, 'This folder is not in this case.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(jsonb_build_object('nBundledetailid', d1, 'cTab', 'X'),
                                                     jsonb_build_object('nBundledetailid', d5, 'cTab', 'Y')))), -1, '1 document(s) are not in this folder.%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(jsonb_build_object('nBundledetailid', d4, 'cTab', 'X')))), -1, '1 document(s) are not in this folder.%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(jsonb_build_object('nBundledetailid', d1, 'cTab', 'X'),
                                                     jsonb_build_object('nBundledetailid', upper(d1), 'cTab', 'Y')))), -1, 'The same document is listed more than once.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(jsonb_build_object('nBundledetailid', d1, 'cTab', repeat('x', 51))))), -1, '1 tab reference(s) are longer than 50%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(jsonb_build_object('nBundledetailid', 'nope', 'cTab', 'X')))), -1, 'A row of the list is not%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(jsonb_build_object('cTab', 'X')))), -1, 'A row of the list has no document id.');
  PERFORM t_expect(t_call(t_req('2', '[]'::jsonb)), -1, 'Send between 1 and 500%');
  PERFORM t_expect(t_call(t_req('2', (SELECT jsonb_agg(jsonb_build_object('nBundledetailid', gen_random_uuid(), 'cTab', 'T')) FROM generate_series(1, 501)))), -1, 'Send between 1 and 500%');
  PERFORM t_expect(t_call(t_req('2', '{"a":1}'::jsonb)), -1, 'The list of tab references is missing.');
  PERFORM t_expect(t_call('{"nCaseid":"00000000-0000-0000-0000-0000000000ca","nSectionid":"00000000-0000-0000-0000-0000000000a1","jTabs":"[]"}'::jsonb), -1, 'The case, the folder or the user is missing.');
  PERFORM t_expect(t_call('{"nMasterid":"bad","nCaseid":"x","nSectionid":"y","jTabs":"[]"}'::jsonb), -1, 'The request is not valid.');
  PERFORM t_same(t_tabs(), before, 'tabs after refusals');
  PERFORM t_same((SELECT count(*)::text FROM "Batchlog"), '0', 'logs after refusals');

  -- Case admin saves: d1 unchanged (same value), d2 '' -> '  B2 ' trimmed, d3 NULL -> blank stays no-change.
  r := t_call(t_req('2', jsonb_build_array(jsonb_build_object('nBundledetailid', d1, 'cTab', 'A1'),
                                          jsonb_build_object('nBundledetailid', d2, 'cTab', '  B2 '),
                                          jsonb_build_object('nBundledetailid', d3, 'cTab', ''))));
  PERFORM t_expect(r, 1, 'Updated');
  PERFORM t_same(r ->> 'nChanged', '1', 'changed count');
  PERFORM t_same(t_tabs(), 'd1=A1 d2=B2 d3=∅ d4=OLD d5=B1', 'tabs after case-admin save');
  PERFORM t_same((r -> 'rows' -> 1 ->> 'cTab'), 'B2', 'returned row in list order');
  PERFORM t_same((SELECT "cFilename" || '|' || "cColumn" || '|' || "cStatus" || '|' || "nCreateId"::text FROM "Batchlog"),
                 'Edit tabs|["Tab","cTab"]|C|00000000-0000-0000-0000-000000000002', 'batch log row');
  PERFORM t_same((SELECT string_agg(column_name || ':' || COALESCE(old_value, '∅') || '>' || new_value || ':' || "isChange", ',') FROM "BatchlogDetail"),
                 'Tab:>B2:true', 'batch log detail');

  -- Super admin clears d1 and sets d3 (inside a sub-folder), with a source name.
  r := t_call(t_req('1', jsonb_build_array(jsonb_build_object('nBundledetailid', d1, 'cTab', ' '),
                                          jsonb_build_object('nBundledetailid', d3, 'cTab', 'C3')))
              || '{"cSource":"tabs.xlsx"}'::jsonb);
  PERFORM t_expect(r, 1, 'Updated');
  PERFORM t_same(t_tabs(), 'd1=∅ d2=B2 d3=C3 d4=OLD d5=B1', 'tabs after super-admin save');
  PERFORM t_same((SELECT "cFilename" || '|' || array_to_string("cBundleids", ',') FROM "Batchlog" WHERE "cFilename" = 'tabs.xlsx'),
                 'tabs.xlsx|00000000-0000-0000-0000-0000000000f1', 'second log row');
  PERFORM t_same((SELECT count(*)::text FROM "BatchlogDetail"), '3', 'detail rows after second save');

  -- Nothing to change: no log row.
  r := t_call(t_req('1', jsonb_build_array(jsonb_build_object('nBundledetailid', d2, 'cTab', 'B2'))));
  PERFORM t_same(r ->> 'nChanged', '0', 'no-op count');
  PERFORM t_same(r ->> 'nBlogid', NULL, 'no-op log id');
  PERFORM t_same((SELECT count(*)::text FROM "Batchlog"), '2', 'logs after no-op');

  -- A plain JSON array (not a string) is accepted too.
  r := t_call(jsonb_set(t_req('1', '[]'), '{jTabs}', jsonb_build_array(jsonb_build_object('nBundledetailid', d2, 'cTab', 'B9'))));
  PERFORM t_expect(r, 1, 'Updated');
  PERFORM t_same(t_tabs(), 'd1=∅ d2=B9 d3=C3 d4=OLD d5=B1', 'tabs after plain-array save');
END $$;

\echo ALL CHECKS PASSED
