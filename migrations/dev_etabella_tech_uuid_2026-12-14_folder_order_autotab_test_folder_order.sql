-- Test 2 of 3 for dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql: arranging sub-folders (PLAN 3.1, 3.3).
-- THROWAWAY DATABASE ONLY (named etabella_rg): it creates its own minimal tables. Never run it against a shared or
-- live database.
--
--   psql -v ON_ERROR_STOP=1 -d etabella_rg -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED".

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"    ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"  ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE "BundleMaster"  ("nBundleid" uuid PRIMARY KEY, "nSectionid" uuid, "nParentBundleid" uuid,
  "cBundlename" varchar(250), "cBundletag" varchar(50), "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "BundleDetail"  ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid, "cTab" varchar(50),
  "cFilename" varchar(500), "cStatus" text, "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "Batchlog" ("nBlogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "cFilename" text, "cColumn" text,
  "dCreateDt" timestamp DEFAULT now(), "cStatus" varchar DEFAULT 'P', "dUpdateDt" timestamp, "cBundleids" uuid[],
  "nCaseid" uuid, "nSectionid" uuid, "nCreateId" uuid, "nUpdateid" uuid);
CREATE TABLE "BatchlogDetail" ("nBLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), column_name text, old_value text,
  new_value text, change_time timestamp DEFAULT CURRENT_TIMESTAMP, "isChange" boolean DEFAULT false, "nBlogid" uuid,
  "nBundledetailid" uuid);

-- ids: u('c1') = 00000000-0000-0000-0000-0000000000c1
CREATE FUNCTION u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-0000-0000-' || lpad(t, 12, '0'))::uuid $$;

-- users: 1 super admin, 2 case admin of ca, 3 member of ca, 4 inactive case admin of ca, 5 case admin of cb
INSERT INTO "UserMaster" VALUES (u('1'), true), (u('2'), false), (u('3'), false), (u('4'), false), (u('5'), false);
INSERT INTO "TeamRelation" VALUES
  (u('ca'), u('2'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (u('ca'), u('3'), '11111111-1111-1111-1111-111111111111', 'A'),
  (u('ca'), u('4'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'D'),
  (u('cb'), u('5'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A');
INSERT INTO "SectionMaster" VALUES (u('a1'), u('ca')), (u('b1'), u('cb'));
-- a1: top folders P "Parent" and T2 "Another"; P holds c1 "Volume Two", c2 "Volume One", c3 "Volume Ten". b1: z1.
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES
  (u('f0'), u('a1'), NULL, 'Parent', 'A'), (u('f2'), u('a1'), NULL, 'Another', 'B'),
  (u('c1'), u('a1'), u('f0'), 'Volume Two', NULL), (u('c2'), u('a1'), u('f0'), 'Volume One', NULL),
  (u('c3'), u('a1'), u('f0'), 'Volume Ten', NULL), (u('e1'), u('b1'), NULL, 'Elsewhere', NULL);

\i :after

CREATE FUNCTION t_call(fn text, params jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor; r record;
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'c') USING params INTO cur;
  FETCH cur INTO r; CLOSE cur;
  RETURN to_jsonb(r);
END $$;
CREATE FUNCTION t_req(usr text, par text, ord jsonb DEFAULT NULL, sec text DEFAULT 'a1', cas text DEFAULT 'ca') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('nMasterid', u(usr), 'nCaseid', u(cas), 'nSectionid', u(sec),
           'nParentBundleid', CASE WHEN par IS NULL THEN NULL ELSE u(par)::text END)
         || CASE WHEN ord IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('jOrder', ord::text) END $$;
CREATE FUNCTION t_ids(VARIADIC ids text[]) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_agg(u(x)) FROM unnest(ids) x $$;
-- the answer's folders as "c3,c1,c2" (+ '*' when new)
CREATE FUNCTION t_list(got jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(right(f ->> 'nBundleid', 2) || CASE WHEN (f ->> 'bNew')::boolean THEN '*' ELSE '' END, ',' ORDER BY (f ->> 'nOrder')::int)
    FROM jsonb_array_elements(got -> 'jFolders') f $$;
CREATE FUNCTION t_expect(got jsonb, msg int, value_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF (got ->> 'msg')::int <> msg OR (got ->> 'value') NOT LIKE value_like THEN
    RAISE EXCEPTION 'expected msg % / "%", got %', msg, value_like, got;
  END IF;
END $$;
CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF; END $$;
CREATE FUNCTION t_counts() RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT count(*) FROM "FolderOrder") || '/' || (SELECT count(*) FROM "FolderOrderLog") $$;

DO $$
DECLARE r jsonb;
BEGIN
  -- no saved order: smart A-Z, nothing new
  r := t_call('et_admin_folder_order_get', t_req('2', 'f0'));
  PERFORM t_expect(r, 1, 'OK');
  PERFORM t_same(t_list(r), 'c2,c1,c3', 'smart order One, Two, Ten');
  PERFORM t_same(r ->> 'bCustom', 'false', 'no custom order yet');
  PERFORM t_same((SELECT string_agg((f ->> 'nSmartOrder') || ':' || (f ->> 'cBundlename'), ',' ORDER BY (f ->> 'nOrder')::int)
                    FROM jsonb_array_elements(r -> 'jFolders') f), '1:Volume One,2:Volume Two,3:Volume Ten', 'names and smart places');

  -- refusals (read and write alike)
  PERFORM t_expect(t_call('et_admin_folder_order_get', t_req('3', 'f0')), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call('et_admin_folder_order_get', t_req('4', 'f0')), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call('et_admin_folder_order_get', t_req('5', 'f0')), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('5', 'f0', t_ids('c3', 'c1', 'c2'))), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call('et_admin_folder_order_reset', t_req('3', 'f0')), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call('et_admin_folder_order_get', t_req('2', 'e1', NULL, 'b1')), -1, 'This section is not in this case.');
  PERFORM t_expect(t_call('et_admin_folder_order_get', t_req('2', 'e1')), -1, 'The folder is not in this section.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('5', 'e1', '[]', 'b1', 'cb') || jsonb_build_object('nParentBundleid', u('f0'))),
                   -1, 'The folder is not in this section.');
  PERFORM t_expect(t_call('et_admin_folder_order_get', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'))), -1,
                   'The case, the section or the user is missing.');
  PERFORM t_expect(t_call('et_admin_folder_order_get', jsonb_build_object('nMasterid', u('2'), 'nCaseid', 'nope', 'nSectionid', u('a1'))), -1,
                   'The request is not valid.');
  PERFORM t_expect(t_call('et_admin_folder_order_get', t_req('2', NULL) || '{"nParentBundleid":"x"}'), -1, 'The request is not valid.');
  PERFORM t_same(t_counts(), '0/0', 'nothing written by refusals');

  -- save: the list must be exactly the current sub-folders
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'f0', t_ids('c3', 'c1'))), -1, 'The sub-folders have changed since the list was opened. Reload and try again.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'f0', t_ids('c3', 'c1', 'c2', 'f2'))), -1, 'The sub-folders have changed since the list was opened. Reload and try again.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'f0', t_ids('c3', 'c1', 'c2', 'e1'))), -1, 'The sub-folders have changed since the list was opened. Reload and try again.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'f0', t_ids('c3', 'c1', 'c1', 'c2'))), -1, 'A folder is listed more than once.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'f0', '["nope"]')), -1, 'The order list is not valid.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'f0', '{"a":1}')), -1, 'The order list is not valid.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'f0')), -1, 'The order list is not valid.');
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'c1', '[]')), -1, 'There are no sub-folders to arrange.');
  PERFORM t_same(t_counts(), '0/0', 'nothing written by refused saves');

  -- a good save
  r := t_call('et_admin_folder_order_save', t_req('2', 'f0', t_ids('c3', 'c1', 'c2')));
  PERFORM t_expect(r, 1, 'Saved');
  PERFORM t_same(r ->> 'nChanged', '1', 'changed');
  PERFORM t_same(t_list(r), 'c3,c1,c2', 'save answers the new order');
  PERFORM t_same(r ->> 'bCustom', 'true', 'custom now');
  PERFORM t_same(t_list(t_call('et_admin_folder_order_get', t_req('2', 'f0'))), 'c3,c1,c2', 'read back');
  PERFORM t_same(t_counts(), '1/1', 'one order, one log row');
  PERFORM t_same((SELECT concat_ws('|', "jBefore", "jAfter", "bActiveAfter", right("nUserid"::text, 1), right("nParentBundleid"::text, 2))
                    FROM "FolderOrderLog"), concat_ws('|', NULL, t_ids('c3', 'c1', 'c2'), true, '2', 'f0'), 'log row');
  -- the same order again: nothing written
  r := t_call('et_admin_folder_order_save', t_req('2', 'f0', t_ids('c3', 'c1', 'c2')));
  PERFORM t_same(r ->> 'nChanged', '0', 'same order: nothing changed');
  PERFORM t_same(t_counts(), '1/1', 'no new log row');
END $$;

DO $$
DECLARE r jsonb;
BEGIN
  -- folders added later go to the end, in smart order, marked new
  INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename") VALUES
    (u('c5'), u('a1'), u('f0'), 'Volume Five'), (u('c4'), u('a1'), u('f0'), 'Volume Four');
  r := t_call('et_admin_folder_order_get', t_req('2', 'f0'));
  PERFORM t_same(t_list(r), 'c3,c1,c2,c4*,c5*', 'new folders at the end, smart order');
  PERFORM t_same((SELECT string_agg(f ->> 'nSmartOrder', ',' ORDER BY (f ->> 'nOrder')::int) FROM jsonb_array_elements(r -> 'jFolders') f),
                 '5,2,1,3,4', 'smart places with the new folders');
  -- a saved folder moved elsewhere is skipped; it is not new in its new place (that one has no saved order)
  UPDATE "BundleMaster" SET "nParentBundleid" = u('f2') WHERE "nBundleid" = u('c1');
  PERFORM t_same(t_list(t_call('et_admin_folder_order_get', t_req('2', 'f0'))), 'c3,c2,c4*,c5*', 'moved folder skipped');
  PERFORM t_same(t_list(t_call('et_admin_folder_order_get', t_req('2', 'f2'))), 'c1', 'moved folder in its new place');
  -- a save from a stale list is refused; a full list is saved, the old order logged
  PERFORM t_expect(t_call('et_admin_folder_order_save', t_req('2', 'f0', t_ids('c3', 'c1', 'c2'))), -1, 'The sub-folders have changed since the list was opened. Reload and try again.');
  r := t_call('et_admin_folder_order_save', t_req('2', 'f0', t_ids('c5', 'c4', 'c3', 'c2')));
  PERFORM t_same(t_list(r), 'c5,c4,c3,c2', 'saved again');
  PERFORM t_same(t_counts(), '1/2', 'second log row');
  PERFORM t_same((SELECT "jBefore"::text FROM "FolderOrderLog" ORDER BY "dCreateDt" DESC, "jBefore" IS NULL LIMIT 1),
                 t_ids('c3', 'c1', 'c2')::text, 'the order before is logged');

  -- back to A-Z: kept (bActive false), logged, read as smart order
  r := t_call('et_admin_folder_order_reset', t_req('2', 'f0'));
  PERFORM t_expect(r, 1, 'Back to A-Z');
  PERFORM t_same(r ->> 'nChanged', '1', 'reset changed');
  PERFORM t_same(t_list(r), 'c2,c4,c5,c3', 'smart order One, Four, Five, Ten');
  PERFORM t_same(r ->> 'bCustom', 'false', 'not custom after reset');
  PERFORM t_same(t_counts(), '1/3', 'row kept, reset logged');
  PERFORM t_same((SELECT "bActive"::text || '|' || "jOrder"::text FROM "FolderOrder"), 'false|' || t_ids('c5', 'c4', 'c3', 'c2')::text, 'old order kept');
  PERFORM t_same((SELECT concat_ws('|', "jBefore", "jAfter", "bActiveAfter") FROM "FolderOrderLog" WHERE "bActiveAfter" = false),
                 concat_ws('|', t_ids('c5', 'c4', 'c3', 'c2'), NULL, false), 'reset log row');
  r := t_call('et_admin_folder_order_reset', t_req('2', 'f0'));
  PERFORM t_same(r ->> 'nChanged', '0', 'second reset changes nothing');
  PERFORM t_same(t_counts(), '1/3', 'no log for a no-op reset');
  -- saving after a reset: nothing active before
  r := t_call('et_admin_folder_order_save', t_req('1', 'f0', t_ids('c3', 'c2', 'c4', 'c5')));
  PERFORM t_same(t_list(r), 'c3,c2,c4,c5', 'super admin saves');
  PERFORM t_same((SELECT concat_ws('|', "jBefore", right("nUserid"::text, 1)) FROM "FolderOrderLog" WHERE "nUserid" = u('1')), '1', 'jBefore null after reset');

  -- the top of the section (no parent folder; '' means the same)
  PERFORM t_same(t_list(t_call('et_admin_folder_order_get', t_req('2', NULL))), 'f2,f0', 'top: Another, Parent');
  r := t_call('et_admin_folder_order_save', t_req('2', NULL, t_ids('f0', 'f2')) || '{"nParentBundleid":""}');
  PERFORM t_same(t_list(r), 'f0,f2', 'top saved');
  PERFORM t_same((SELECT count(*)::text FROM "FolderOrder" WHERE "nParentBundleid" = '00000000-0000-0000-0000-000000000000'), '1', 'top stored under the zero id');
  PERFORM t_same(t_list(t_call('et_admin_folder_order_get', t_req('2', NULL))), 'f0,f2', 'top read back');
  -- other sections are not affected
  PERFORM t_same(t_list(t_call('et_admin_folder_order_get', t_req('5', NULL, NULL, 'b1', 'cb'))), 'e1', 'other case top');
END $$;

\echo ALL CHECKS PASSED
