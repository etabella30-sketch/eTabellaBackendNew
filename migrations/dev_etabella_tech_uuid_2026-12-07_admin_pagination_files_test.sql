-- Test for dev_etabella_tech_uuid_2026-12-07_admin_pagination_files.sql.
-- THROWAWAY DATABASE ONLY: it creates its own minimal tables. Never run it against a shared or live database.
--
--   psql -v ON_ERROR_STOP=1 -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-07_admin_pagination_files.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED".

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"    ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"  ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE "BundleMaster"  ("nBundleid" uuid PRIMARY KEY, "nParentBundleid" uuid, "cBundlename" text);
CREATE TABLE "BundleDetail"  ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid, "cTab" varchar(50),
  "cStatus" text, "cFiletype" text, "cIsindex" boolean, "cRefpage" text, "cPage" text, "cFilename" text);

-- users: 1 super admin, 2 case admin of A, 3 ordinary member of A, 4 case admin of A but inactive, 5 case admin of B
INSERT INTO "UserMaster" VALUES ('00000000-0000-0000-0000-000000000001', true), ('00000000-0000-0000-0000-000000000002', false),
  ('00000000-0000-0000-0000-000000000003', false), ('00000000-0000-0000-0000-000000000004', false), ('00000000-0000-0000-0000-000000000005', false);
INSERT INTO "TeamRelation" VALUES
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000002', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000003', '11111111-1111-1111-1111-111111111111', 'A'),
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000004', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'D'),
  ('00000000-0000-0000-0000-0000000000cb', '00000000-0000-0000-0000-000000000005', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A');
INSERT INTO "SectionMaster" VALUES ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000ca'),
  ('00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000000cb');
-- folders: Pleadings (top) > Claim > Annexes
INSERT INTO "BundleMaster" VALUES ('00000000-0000-0000-0000-00000000f001', NULL, 'Pleadings'),
  ('00000000-0000-0000-0000-00000000f002', '00000000-0000-0000-0000-00000000f001', 'Claim'),
  ('00000000-0000-0000-0000-00000000f003', '00000000-0000-0000-0000-00000000f002', 'Annexes');
-- section a1: d1 numbered; d2 (A2, in Annexes) and d3 (A3, at the top of the section) not numbered; d4 no tab, not
-- numbered; d5 (A10) not numbered; d10 no tab but numbered (old numbers).
-- not listed: a TXT, a deleted PDF, an index PDF, a PDF in a folder that no longer exists, a PDF of another section
INSERT INTO "BundleDetail" VALUES
  ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A1', 'C', 'PDF', false, '1-3', '1-3', 'one.pdf'),
  ('00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f003', 'A2', 'C', 'pdf', false, NULL, '1-5', 'two.pdf'),
  ('00000000-0000-0000-0000-0000000000d3', '00000000-0000-0000-0000-0000000000a1', NULL, 'A3', 'C', 'PDF', NULL, '', '1-2', 'three.pdf'),
  ('00000000-0000-0000-0000-0000000000d4', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f002', '  ', 'C', 'PDF', false, NULL, '1-1', 'four.pdf'),
  ('00000000-0000-0000-0000-0000000000d5', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A10', 'C', 'PDF', false, NULL, NULL, 'five.pdf'),
  ('00000000-0000-0000-0000-0000000000d6', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A6', 'C', 'TXT', false, NULL, NULL, 'six.txt'),
  ('00000000-0000-0000-0000-0000000000d7', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A7', 'D', 'PDF', false, NULL, '1-1', 'seven.pdf'),
  ('00000000-0000-0000-0000-0000000000d8', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A8', 'C', 'PDF', true, NULL, '1-1', 'eight.pdf'),
  ('00000000-0000-0000-0000-0000000000d9', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000dead', 'A9', 'C', 'PDF', false, NULL, '1-1', 'nine.pdf'),
  ('00000000-0000-0000-0000-0000000000da', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', NULL, 'C', 'PDF', false, '7-9', '1-3', 'ten.pdf'),
  ('00000000-0000-0000-0000-0000000000db', '00000000-0000-0000-0000-0000000000b1', NULL, 'B1', 'C', 'PDF', false, NULL, '1-1', 'other.pdf');

-- the natural tab order the app keeps in "sorted_tab" (A10 after A2 and A3)
ALTER TABLE "BundleDetail" ADD COLUMN sorted_tab text[];
UPDATE "BundleDetail" SET sorted_tab = ARRAY[left("cTab", 1), lpad(substr("cTab", 2), 10, '0')] WHERE "cTab" ~ '^A[0-9]+$';

\i :after

DO $$
DECLARE rec record; before text; ids text; got text; c1 refcursor := 'c1'; n int;
  sA constant text := '00000000-0000-0000-0000-0000000000a1';
  sB constant text := '00000000-0000-0000-0000-0000000000b1';
  cA constant text := '00000000-0000-0000-0000-0000000000ca';
  su constant text := '00000000-0000-0000-0000-000000000001';
BEGIN
  SELECT md5(string_agg(t::text, ',' ORDER BY "nBundledetailid")) INTO before FROM "BundleDetail" t;

  -- not paginated: natural tab order (A2, A3, A10), files without a tab last; every one says the total
  PERFORM et_admin_pagination_files(json_build_object('nMasterid', su, 'nCaseid', cA, 'nSectionid', sA, 'cState', 'unnumbered'), 'c1');
  ids := ''; n := 0;
  LOOP FETCH c1 INTO rec; EXIT WHEN NOT FOUND;
    IF rec.msg <> 1 OR rec."nTotal" <> 4 THEN RAISE EXCEPTION 'unnumbered row wrong: %', row_to_json(rec); END IF;
    ids := ids || right(rec."nBundledetailid"::text, 2) || ' '; n := n + 1;
    IF rec."nBundledetailid" = '00000000-0000-0000-0000-0000000000d2' THEN got := rec."jPath"::text; END IF;
    IF rec."nBundledetailid" = '00000000-0000-0000-0000-0000000000d3' AND rec."jPath"::text <> '[]' THEN
      RAISE EXCEPTION 'top-of-section file has a path: %', rec."jPath"; END IF;
  END LOOP; CLOSE c1;
  IF ids <> 'd2 d3 d5 d4 ' THEN RAISE EXCEPTION 'unnumbered list wrong: %', ids; END IF;
  -- the path from the top folder down
  IF (got::json -> 0 ->> 'name') <> 'Pleadings' OR (got::json -> 1 ->> 'name') <> 'Claim' OR (got::json -> 2 ->> 'name') <> 'Annexes'
     OR json_array_length(got::json) <> 3 OR (got::json -> 2 ->> 'id') <> '00000000-0000-0000-0000-00000000f003' THEN
    RAISE EXCEPTION 'path wrong: %', got;
  END IF;

  -- without a tab: d4 and d10 (numbered or not), and nothing else
  PERFORM et_admin_pagination_files(json_build_object('nMasterid', '00000000-0000-0000-0000-000000000002', 'nCaseid', cA, 'nSectionid', sA, 'cState', 'notab'), 'c1');
  ids := '';
  LOOP FETCH c1 INTO rec; EXIT WHEN NOT FOUND;
    IF rec."nTotal" <> 2 THEN RAISE EXCEPTION 'notab total wrong: %', row_to_json(rec); END IF;
    ids := ids || right(rec."nBundledetailid"::text, 2) || ' ';
  END LOOP; CLOSE c1;
  IF ids <> 'd4 da ' THEN RAISE EXCEPTION 'notab list wrong: %', ids; END IF;

  -- nLimit: fewer rows, the total still all of them
  PERFORM et_admin_pagination_files(json_build_object('nMasterid', su, 'nCaseid', cA, 'nSectionid', sA, 'cState', 'unnumbered', 'nLimit', 2), 'c1');
  n := 0;
  LOOP FETCH c1 INTO rec; EXIT WHEN NOT FOUND; n := n + 1;
    IF rec."nTotal" <> 4 THEN RAISE EXCEPTION 'limited total wrong'; END IF; END LOOP; CLOSE c1;
  IF n <> 2 THEN RAISE EXCEPTION 'limit not kept: % rows', n; END IF;

  -- ordinary member, inactive Case Admin, Case Admin of another case: refused, no files
  FOR rec IN SELECT unnest(ARRAY['00000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000005']) AS who LOOP
    PERFORM et_admin_pagination_files(json_build_object('nMasterid', rec.who, 'nCaseid', cA, 'nSectionid', sA, 'cState', 'unnumbered'), 'c1');
    DECLARE r2 record; BEGIN
      FETCH c1 INTO r2; CLOSE c1;
      IF r2.msg <> -1 THEN RAISE EXCEPTION 'user % was not refused', rec.who; END IF;
    END;
  END LOOP;

  -- a section of another case, asked for under case A: refused
  PERFORM et_admin_pagination_files(json_build_object('nMasterid', su, 'nCaseid', cA, 'nSectionid', sB, 'cState', 'unnumbered'), 'c1');
  FETCH c1 INTO rec; CLOSE c1;
  IF rec.msg <> -1 THEN RAISE EXCEPTION 'section of another case was listed'; END IF;

  -- unknown list and missing ids: refused
  PERFORM et_admin_pagination_files(json_build_object('nMasterid', su, 'nCaseid', cA, 'nSectionid', sA, 'cState', 'everything'), 'c1');
  FETCH c1 INTO rec; CLOSE c1;
  IF rec.msg <> -1 THEN RAISE EXCEPTION 'unknown list was accepted'; END IF;
  PERFORM et_admin_pagination_files(json_build_object('nMasterid', su, 'nCaseid', cA, 'cState', 'notab'), 'c1');
  FETCH c1 INTO rec; CLOSE c1;
  IF rec.msg <> -1 THEN RAISE EXCEPTION 'missing section was accepted'; END IF;

  -- nothing written
  IF before <> (SELECT md5(string_agg(t::text, ',' ORDER BY "nBundledetailid")) FROM "BundleDetail" t) THEN
    RAISE EXCEPTION 'BundleDetail changed';
  END IF;
  RAISE NOTICE 'ALL CHECKS PASSED';
END $$;
