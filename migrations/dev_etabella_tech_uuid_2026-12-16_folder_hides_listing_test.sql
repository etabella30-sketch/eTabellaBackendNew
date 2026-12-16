-- Test of dev_etabella_tech_uuid_2026-12-16_folder_hides_listing.sql (finding S2 Phase 2 + audit fix F1: folder listing,
-- sub-folder lists and folder-name search ignored folder hides and private sections). Runs ONLY in a new database whose
-- name starts with etabella_scratch_s2_l and whose tables are empty: a schema-only copy of the isolated stack's database
-- with the Phase 1 helpers in place, for example
--   createdb etabella_scratch_s2_l1 && pg_restore -s -d etabella_scratch_s2_l1 <a directory dump of etabella>
--   psql -d etabella_scratch_s2_l1 -f dev_etabella_tech_uuid_2026-12-16_search_folder_hides.sql         (Phase 1 helpers)
--   psql -d etabella_scratch_s2_l1 -v before=<the Phase 2 listing rollback> -v migration=<the Phase 2 listing migration> \
--        -f <this file>                                                         (GREEN: every check PASS)
--   ... the same without -v migration                                           (RED: production's bodies, checks FAIL)
-- -v before installs production's four bodies (the rollback script is exactly those), so "before" is production, not the
-- isolated stack's older copies. The isolated stack's schema lacks two BundleMaster columns production has
-- ("nFileCount", "nHierarchyDepth", both integer default 0): this test adds them to ITS OWN scratch database first.
-- It loads a small fixture (one case, fixed ids starting 5e2), records every call with the bodies in place, applies the
-- migration when -v migration is given, records the same calls again and checks them. Each check prints PASS or FAIL;
-- the run ends with an error when any check failed. Nothing outside the fixture is read or written.
--
-- Fixture (case K; MB = Master Bundle, shared; CBA / CBB / CBC = A's / B's / C's private core bundle):
--   MB  TOP "Zebra Top folder" (hidden from A, from G and from super admin S: own BMPermission rows)
--         SUB "Zebra Sub folder" (hidden from A: own row, as the 2.0 hide wrote it)
--           LATER "Zebra Later folder" (made after the hide: NO row of its own)
--       VIS "Zebra Visible"  >  VISSUB "Zebra Visible sub"
--       LX "Zebra Loop X" <-> LY "Zebra Loop Y" (each other's parent; A hides LX)
--       documents: top (TOP), sub (SUB), later (LATER), vis + fh (VIS; fh is file-hidden from A and S), loop (LY),
--                  root (no folder)
--   CBA  CA1 "A core"; CA2 "Stray copy" whose parent is B's CB1 (a cross-section link, audit X1); CA4 "Cross hidden"
--        whose parent is SUB (hidden from A). A assigned "sub" (hidden folder) and "vis" into CA1.
--   CBB  CB1 "B private" > CB1S "Zebra private sub"; document priv in CB1; B assigned "top" into CB1.
--        D and G have a section share of CBB (G also hides TOP); F a folder share of CB1 with no section.
--   CBC  CC1 "Cross C" whose parent is VIS (a cross-section link into a section C may read).
--   A second case K2 with one loose document "other" in its own Master Bundle MB2: no call about K may answer it.
--   Users: A (hides), B (owns CBB), C (no hides), D, F, G (shares), S (super admin with hides).
\set ON_ERROR_STOP 1
SET client_min_messages = warning;
SET statement_timeout = '20s';

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s2\_l%' THEN
    RAISE EXCEPTION 'This test runs only in a new database whose name starts with etabella_scratch_s2_l, not "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM "BundleMaster") OR EXISTS (SELECT 1 FROM "BundleDetail") OR EXISTS (SELECT 1 FROM "UserMaster") THEN
    RAISE EXCEPTION '% is not empty: use a new schema-only copy.', current_database();
  END IF;
  IF to_regprocedure('public.et_hidden_folder_ids(uuid)') IS NULL OR to_regprocedure('public.et_section_visible(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply the Phase 1 migration (search_folder_hides) to this scratch database first.';
  END IF;
END $guard$;

-- production's BundleMaster columns the isolated stack lacks (this scratch database only; the guard above checked its name)
ALTER TABLE "BundleMaster" ADD COLUMN IF NOT EXISTS "nFileCount" integer DEFAULT 0;
ALTER TABLE "BundleMaster" ADD COLUMN IF NOT EXISTS "nHierarchyDepth" smallint DEFAULT 0;

\if :{?before}
\echo == installing the production bodies from :before
\i :before
\else
\echo == -v before is required (the Phase 2 listing rollback script = the production bodies)
DO $$ BEGIN RAISE EXCEPTION 'missing -v before'; END $$;
\endif

CREATE TEMP TABLE installed AS
SELECT f AS fn, md5(replace(pg_get_functiondef(f::regprocedure), chr(13), '')) AS md5
  FROM unnest(ARRAY['public.et_bundles(json,refcursor)', 'public.et_bundledetail(json,refcursor)',
                    'public.et_bundle_search(json,refcursor)', 'elastic.et_bundles(json,refcursor)']) f;
SELECT * FROM installed ORDER BY fn;

-- ===== fixture (sym triggers off: this is a throwaway copy) =====
SET session_replication_role = replica;
INSERT INTO "UserMaster" ("nUserid", "isAdmin") VALUES
  ('5e200000-0000-4000-8000-00000000000a', false), ('5e200000-0000-4000-8000-00000000000b', false),
  ('5e200000-0000-4000-8000-00000000000c', false), ('5e200000-0000-4000-8000-00000000000d', false),
  ('5e200000-0000-4000-8000-00000000000f', false), ('5e200000-0000-4000-8000-000000000006', false),
  ('5e200000-0000-4000-8000-000000000005', true);
INSERT INTO "SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype", "nUserid") VALUES
  ('5e250000-0000-4000-8000-000000000001', '5e2c0000-0000-4000-8000-000000000001', 'Master Bundle', 'MB', NULL),
  ('5e250000-0000-4000-8000-00000000000a', '5e2c0000-0000-4000-8000-000000000001', 'My bundle', 'CB', '5e200000-0000-4000-8000-00000000000a'),
  ('5e250000-0000-4000-8000-00000000000b', '5e2c0000-0000-4000-8000-000000000001', 'My bundle', 'CB', '5e200000-0000-4000-8000-00000000000b'),
  ('5e250000-0000-4000-8000-00000000000c', '5e2c0000-0000-4000-8000-000000000001', 'My bundle', 'CB', '5e200000-0000-4000-8000-00000000000c'),
  ('5e250000-0000-4000-8000-000000000002', '5e2c0000-0000-4000-8000-000000000002', 'Master Bundle', 'MB', NULL);
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundletag", "cBundlename") VALUES
  ('5e2b0000-0000-4000-8000-000000000001', '5e250000-0000-4000-8000-000000000001', NULL, 'A', 'Zebra Top folder'),
  ('5e2b0000-0000-4000-8000-000000000002', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000001', 'A.1', 'Zebra Sub folder'),
  ('5e2b0000-0000-4000-8000-000000000003', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000002', 'A.1.1', 'Zebra Later folder'),
  ('5e2b0000-0000-4000-8000-000000000004', '5e250000-0000-4000-8000-000000000001', NULL, 'B', 'Zebra Visible'),
  ('5e2b0000-0000-4000-8000-000000000005', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'B.1', 'Zebra Visible sub'),
  ('5e2b0000-0000-4000-8000-000000000006', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000007', 'L', 'Zebra Loop X'),
  ('5e2b0000-0000-4000-8000-000000000007', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000006', 'L.1', 'Zebra Loop Y'),
  ('5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', NULL, 'CA', 'A core'),
  ('5e2b0000-0000-4000-8000-0000000000a2', '5e250000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-00000000000b', 'CA.2', 'Stray copy'),
  ('5e2b0000-0000-4000-8000-0000000000a4', '5e250000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000002', 'CA.4', 'Cross hidden'),
  ('5e2b0000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', NULL, 'P', 'B private'),
  ('5e2b0000-0000-4000-8000-00000000000c', '5e250000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-00000000000b', 'P.1', 'Zebra private sub'),
  ('5e2b0000-0000-4000-8000-0000000000c1', '5e250000-0000-4000-8000-00000000000c', '5e2b0000-0000-4000-8000-000000000004', 'CC.1', 'Cross C');
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cFilename", "cTab", "cExhibitno", "dIntrestDt", "cStatus", "cFiletype", "cPage") VALUES
  ('5e2d0000-0000-4000-8000-000000000001', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000001', 'Zebra top.pdf', 'Z1', 'Z-001', NULL, 'C', 'pdf', '1-2'),
  ('5e2d0000-0000-4000-8000-000000000002', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000002', 'Zebra sub.pdf', 'Z1.1', NULL, NULL, 'C', 'pdf', '3-4'),
  ('5e2d0000-0000-4000-8000-000000000003', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000003', 'Zebra later.pdf', 'Z1.1.1', NULL, '2015-05-05', 'C', 'pdf', '5-6'),
  ('5e2d0000-0000-4000-8000-000000000004', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'Zebra visible.pdf', 'Z2', 'Z-002', NULL, 'C', 'pdf', '7-8'),
  ('5e2d0000-0000-4000-8000-000000000005', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'Zebra filehide.pdf', 'Z3', NULL, NULL, 'C', 'pdf', '9'),
  ('5e2d0000-0000-4000-8000-000000000006', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000007', 'Zebra loop.pdf', 'Z4', NULL, NULL, 'C', 'pdf', '10'),
  ('5e2d0000-0000-4000-8000-000000000007', '5e250000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-00000000000b', 'Zebra private.pdf', 'P1', NULL, NULL, 'C', 'pdf', '1'),
  ('5e2d0000-0000-4000-8000-000000000008', '5e250000-0000-4000-8000-000000000001', NULL, 'Zebra rootdoc.pdf', 'Z0', NULL, NULL, 'C', 'pdf', '11'),
  ('5e2d0000-0000-4000-8000-000000000009', '5e250000-0000-4000-8000-000000000002', NULL, 'Other case.pdf', 'O1', NULL, NULL, 'C', 'pdf', '1');
INSERT INTO "BMPermission" ("nUserid", "nBundleid") VALUES
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000001'),
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000002'),
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000006'),
  ('5e200000-0000-4000-8000-000000000006', '5e2b0000-0000-4000-8000-000000000001'),
  ('5e200000-0000-4000-8000-000000000005', '5e2b0000-0000-4000-8000-000000000001');
INSERT INTO "BDPermission" ("nUserid", "nBundledetailid") VALUES
  ('5e200000-0000-4000-8000-00000000000a', '5e2d0000-0000-4000-8000-000000000005'),
  ('5e200000-0000-4000-8000-000000000005', '5e2d0000-0000-4000-8000-000000000005');
INSERT INTO "BDAssignment" ("nBundledetailid", "nBundleid", "nSectionid", "nUserid") VALUES
  ('5e2d0000-0000-4000-8000-000000000002', '5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', '5e200000-0000-4000-8000-00000000000a'),
  ('5e2d0000-0000-4000-8000-000000000004', '5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', '5e200000-0000-4000-8000-00000000000a'),
  ('5e2d0000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', '5e200000-0000-4000-8000-00000000000b');
INSERT INTO "BDShare" ("nUserid", "nMasterid", "nSectionid", "nBundleid", "nBundledetailid") VALUES
  ('5e200000-0000-4000-8000-00000000000d', '5e200000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', NULL, NULL),
  ('5e200000-0000-4000-8000-000000000006', '5e200000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', NULL, NULL),
  ('5e200000-0000-4000-8000-00000000000f', '5e200000-0000-4000-8000-00000000000b', NULL, '5e2b0000-0000-4000-8000-00000000000b', NULL);
SET session_replication_role = origin;

-- ===== call helpers =====
CREATE TEMP TABLE ids(k text PRIMARY KEY, id uuid);
INSERT INTO ids VALUES
 ('A','5e200000-0000-4000-8000-00000000000a'),('B','5e200000-0000-4000-8000-00000000000b'),('C','5e200000-0000-4000-8000-00000000000c'),
 ('D','5e200000-0000-4000-8000-00000000000d'),('F','5e200000-0000-4000-8000-00000000000f'),('G','5e200000-0000-4000-8000-000000000006'),
 ('S','5e200000-0000-4000-8000-000000000005'),('K','5e2c0000-0000-4000-8000-000000000001'),
 ('MB','5e250000-0000-4000-8000-000000000001'),('CBA','5e250000-0000-4000-8000-00000000000a'),('CBB','5e250000-0000-4000-8000-00000000000b'),
 ('CBC','5e250000-0000-4000-8000-00000000000c'),
 ('TOP','5e2b0000-0000-4000-8000-000000000001'),('SUB','5e2b0000-0000-4000-8000-000000000002'),('LATER','5e2b0000-0000-4000-8000-000000000003'),
 ('VIS','5e2b0000-0000-4000-8000-000000000004'),('VISSUB','5e2b0000-0000-4000-8000-000000000005'),('LX','5e2b0000-0000-4000-8000-000000000006'),
 ('LY','5e2b0000-0000-4000-8000-000000000007'),('CA1','5e2b0000-0000-4000-8000-00000000000a'),('CA2','5e2b0000-0000-4000-8000-0000000000a2'),
 ('CA4','5e2b0000-0000-4000-8000-0000000000a4'),('CB1','5e2b0000-0000-4000-8000-00000000000b'),('CB1S','5e2b0000-0000-4000-8000-00000000000c'),
 ('CC1','5e2b0000-0000-4000-8000-0000000000c1'),
 ('top','5e2d0000-0000-4000-8000-000000000001'),('sub','5e2d0000-0000-4000-8000-000000000002'),('later','5e2d0000-0000-4000-8000-000000000003'),
 ('vis','5e2d0000-0000-4000-8000-000000000004'),('fh','5e2d0000-0000-4000-8000-000000000005'),('loop','5e2d0000-0000-4000-8000-000000000006'),
 ('priv','5e2d0000-0000-4000-8000-000000000007'),('root','5e2d0000-0000-4000-8000-000000000008'),
 ('other','5e2d0000-0000-4000-8000-000000000009'),('MB2','5e250000-0000-4000-8000-000000000002');
CREATE FUNCTION pg_temp.i(k text) RETURNS uuid LANGUAGE sql STABLE AS $f$ SELECT id FROM ids WHERE ids.k = $1 $f$;
CREATE FUNCTION pg_temp.k(u uuid) RETURNS text LANGUAGE sql STABLE AS $f$ SELECT coalesce((SELECT ids.k FROM ids WHERE ids.id = $1), '?') $f$;
-- One call: kind L = et_bundles (sub-folders), D = et_bundledetail (folder listing), F = et_bundle_search (folder-name
-- search; sec 'K' = case-wide), E = elastic.et_bundles; who and sec are fixture keys; extra is JSON whose text values may
-- name fixture keys as {KEY}.
CREATE FUNCTION pg_temp.q(kind text, who text, sec text, extra text) RETURNS json LANGUAGE plpgsql STABLE AS $f$
DECLARE x text := extra; r record; base jsonb;
BEGIN
  FOR r IN SELECT ids.k, ids.id FROM ids ORDER BY length(ids.k) DESC LOOP x := replace(x, '{' || r.k || '}', r.id::text); END LOOP;
  base := jsonb_build_object('nMasterid', pg_temp.i(who), 'pageNumber', 1);
  IF kind = 'F' AND sec = 'K' THEN base := base || jsonb_build_object('nCaseid', pg_temp.i('K'));
  ELSE base := base || jsonb_build_object('nSectionid', pg_temp.i(sec)); END IF;
  IF kind = 'D' THEN base := base || '{"cFiletype":"ALL","cSortby":"cTab","cSorttype":"ASC"}'::jsonb; END IF;
  RETURN (base || x::jsonb)::json;
END $f$;
-- The rows of one call as fixture keys ("doc:vis" / "dir:VISSUB"), sorted; the folder listing's nResultTotal (others:
-- the row count); a fingerprint of the whole answer in its order.
CREATE FUNCTION pg_temp.run(kind text, p json, OUT keys text, OUT total int, OUT nrows int, OUT fp text) LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; j jsonb; acc text := ''; ks text[] := '{}';
BEGIN
  nrows := 0;
  IF kind = 'L' THEN SELECT x INTO c FROM public.et_bundles(p, 's2l') x;
  ELSIF kind = 'D' THEN SELECT x INTO c FROM public.et_bundledetail(p, 's2l') x;
  ELSIF kind = 'F' THEN SELECT x INTO c FROM public.et_bundle_search(p, 's2l') x;
  ELSE SELECT x INTO c FROM elastic.et_bundles(p, 's2l') x; END IF;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND;
    j := to_jsonb(r); acc := acc || j::text || E'\n'; nrows := nrows + 1;
    IF kind = 'D' THEN total := (j ->> 'nResultTotal')::int; END IF;
    ks := ks || CASE WHEN j ->> 'nBundledetailid' IS NULL THEN 'dir:' || pg_temp.k((j ->> 'nBundleid')::uuid)
                     ELSE 'doc:' || pg_temp.k((j ->> 'nBundledetailid')::uuid) END;
  END LOOP;
  CLOSE c;
  keys := (SELECT coalesce(string_agg(x, ',' ORDER BY x), '') FROM unnest(ks) x);
  total := CASE WHEN kind = 'D' THEN coalesce(total, 0) ELSE nrows END;
  fp := md5(acc);
END $f$;

CREATE TEMP TABLE calls(n int PRIMARY KEY, kind text, who text, sec text, extra text, want text, parity boolean);
-- want = the fixture keys the FIXED bodies must answer (sorted; NULL = only "unchanged"); parity = byte-identical to before.
INSERT INTO calls VALUES
 -- et_bundles: the sub-folders of a section (no nBundleid) or of a folder
 ( 1,'L','A','MB', '{}',                      'dir:VIS', false),
 ( 2,'L','C','MB', '{}',                      'dir:TOP,dir:VIS', true),
 ( 3,'L','A','MB', '{"nBundleid":"{TOP}"}',   '', false),
 ( 4,'L','A','MB', '{"nBundleid":"{SUB}"}',   '', false),          -- LATER has no row of its own
 ( 5,'L','C','MB', '{"nBundleid":"{SUB}"}',   'dir:LATER', true),
 ( 6,'L','S','MB', '{"nBundleid":"{SUB}"}',   'dir:LATER', true),  -- super admin: folder hides do not limit (D2 a)
 ( 7,'L','A','MB', '{"nBundleid":"{LX}"}',    '', false),          -- loop
 ( 8,'L','A','CBB','{}',                      '', false),          -- someone else's private section (S2-f)
 ( 9,'L','C','CBB','{}',                      '', false),
 (10,'L','B','CBB','{}',                      'dir:CB1', true),
 (11,'L','D','CBB','{}',                      'dir:CB1', true),
 (12,'L','F','CBB','{}',                      'dir:CB1', true),
 (13,'L','G','CBB','{}',                      'dir:CB1', false),
 (14,'L','A','CBA','{}',                      'dir:CA1', false),
 (15,'L','A','CBB','{"nBundleid":"{CB1}"}',   '', false),
 (16,'L','A','CBA','{"nBundleid":"{SUB}"}',   '', false),          -- CA4 lies below A's hidden SUB
 (17,'L','C','MB', '{"nBundleid":"{VIS}"}',   'dir:VISSUB', true),
 (18,'L','C','CBC','{"nBundleid":"{VIS}"}',   'dir:CC1', true),
 -- et_bundledetail: documents and sub-folders of a folder, of a whole section (no nBundleid), or loose (nBundleid null)
 (21,'D','A','MB', '{"nBundleid":"{SUB}"}',   '', false),
 (22,'D','A','MB', '{"nBundleid":"{TOP}"}',   '', false),
 (23,'D','A','MB', '{"nBundleid":"{LATER}"}', '', false),
 (24,'D','A','MB', '{"nBundleid":"{VIS}"}',   'dir:VISSUB,doc:vis', false),
 (25,'D','C','MB', '{"nBundleid":"{VIS}"}',   'dir:VISSUB,doc:fh,doc:vis', true),
 (26,'D','C','MB', '{"nBundleid":"{SUB}"}',   'dir:LATER,doc:sub', true),
 (27,'D','S','MB', '{"nBundleid":"{SUB}"}',   'dir:LATER,doc:sub', true),
 (28,'D','A','MB', '{}',                      'doc:root,doc:vis', false),
 (29,'D','C','MB', '{}',                      'doc:fh,doc:later,doc:loop,doc:root,doc:sub,doc:top,doc:vis', false), -- X-CASE: was every document of every case
 (30,'D','A','MB', '{"nBundleid":null}',      'doc:root', false),
 (31,'D','A','CBA','{"nBundleid":"{CA1}"}',   'doc:vis', false),   -- "sub" is assigned here but its folder is hidden (D3 a)
 (32,'D','C','CBA','{"nBundleid":"{CA1}"}',   '', false),          -- A's private bundle (S2-f)
 (33,'D','B','CBB','{"nBundleid":"{CB1}"}',   NULL, true),
 (34,'D','D','CBB','{"nBundleid":"{CB1}"}',   NULL, true),
 (35,'D','G','CBB','{"nBundleid":"{CB1}"}',   'doc:priv', false),  -- B's assignment of "top": G hides TOP (D3 a)
 (36,'D','A','CBB','{"nBundleid":"{CB1}"}',   '', false),
 (37,'D','C','CBB','{"nBundleid":"{CB1}"}',   '', false),
 (38,'D','F','CBB','{"nBundleid":"{CB1}"}',   NULL, true),
 (39,'D','A','MB', '{"nBundleid":"{LX}"}',    '', false),
 (40,'D','A','CBA','{"nBundleid":"{SUB}"}',   '', false),
 (41,'D','C','MB', '{"nBundleid":null}',      'doc:root', true),
 -- et_bundle_search: folder names, case-wide (sec K) or in one section; ancestors come with each match
 (51,'F','A','K',  '{"cSearch":"Later"}',     '', false),          -- S2-e: no hidden match, no hidden parent above it
 (52,'F','A','K',  '{"cSearch":"Zebra"}',     'dir:VIS,dir:VISSUB', false),
 (53,'F','C','K',  '{"cSearch":"Zebra"}',     'dir:LATER,dir:LX,dir:LY,dir:SUB,dir:TOP,dir:VIS,dir:VISSUB', true),
 (54,'F','A','K',  '{"cSearch":"Stray"}',     'dir:CA2', false),   -- X1 / F1: not B's private parent CB1 above it
 (55,'F','B','K',  '{"cSearch":"Stray"}',     '', true),
 (56,'F','C','K',  '{"cSearch":"Cross C"}',   'dir:CC1,dir:VIS', true), -- a parent in a section C may read: kept
 (57,'F','A','K',  '{"cSearch":"Cross hidden"}', '', false),
 (58,'F','S','K',  '{"cSearch":"Zebra"}',     NULL, true),
 (59,'F','F','K',  '{"cSearch":"private"}',   'dir:CB1,dir:CB1S', true),
 (60,'F','A','MB', '{"cSearch":"Zebra"}',     'dir:VIS,dir:VISSUB', false),
 (61,'F','G','K',  '{"cSearch":"Zebra"}',     'dir:LX,dir:LY,dir:VIS,dir:VISSUB', false),
 (62,'F','C','K',  '{"cSearch":"Stray"}',     '', true),
 -- elastic.et_bundles: from content-search hits (jElasticBundles) up to the children of nBundleid
 (71,'E','A','MB', '{"nBundleid":"{SUB}","jElasticBundles":"[\"{LATER}\"]"}', '', false),
 (72,'E','C','MB', '{"nBundleid":"{SUB}","jElasticBundles":"[\"{LATER}\"]"}', 'dir:LATER', true),
 (73,'E','A','CBB','{"nBundleid":"{CB1}","jElasticBundles":"[\"{CB1S}\"]"}', '', false),
 (74,'E','A','MB', '{"jElasticBundles":"[\"{VISSUB}\"]"}', 'dir:VIS', false),
 (75,'E','S','MB', '{"nBundleid":"{SUB}","jElasticBundles":"[\"{LATER}\"]"}', 'dir:LATER', true),
 (76,'E','B','CBB','{"nBundleid":"{CB1}","jElasticBundles":"[\"{CB1S}\"]"}', 'dir:CB1S', true);

CREATE TEMP TABLE before AS SELECT c.n, r.* FROM calls c, LATERAL pg_temp.run(c.kind, pg_temp.q(c.kind, c.who, c.sec, c.extra)) r;

\if :{?migration}
\echo == applying :migration
\i :migration
\else
\echo == no -v migration: checking the bodies in place (RED run)
\endif

SET statement_timeout = '20s';
CREATE TEMP TABLE after AS SELECT c.n, r.* FROM calls c, LATERAL pg_temp.run(c.kind, pg_temp.q(c.kind, c.who, c.sec, c.extra)) r;

CREATE TEMP TABLE results(name text, ok boolean, detail text);
INSERT INTO results
SELECT format('call %s %s %s in %s %s', c.n, c.kind, c.who, c.sec, c.extra), a.keys = c.want AND a.total = a.nrows,
       format('got [%s] total %s rows %s; want [%s]', a.keys, a.total, a.nrows, c.want)
  FROM calls c JOIN after a USING (n) WHERE c.want IS NOT NULL;
INSERT INTO results
SELECT format('parity %s %s %s in %s %s', c.n, c.kind, c.who, c.sec, c.extra), b.fp = a.fp,
       format('before [%s] %s / after [%s] %s', b.keys, b.fp, a.keys, a.fp)
  FROM calls c JOIN before b USING (n) JOIN after a USING (n) WHERE c.parity;
-- a caller only ever loses rows: every row after was there before
INSERT INTO results
SELECT format('only removals %s %s %s in %s', c.n, c.kind, c.who, c.sec),
       NOT EXISTS (SELECT 1 FROM unnest(string_to_array(NULLIF(a.keys, ''), ',')) x WHERE x <> ALL (string_to_array(b.keys, ','))),
       format('before [%s] after [%s]', b.keys, a.keys)
  FROM calls c JOIN before b USING (n) JOIN after a USING (n) WHERE NOT c.parity;
-- no call about case K answers the other case's document (any kind, any caller)
INSERT INTO results
SELECT format('other case %s %s %s in %s %s', c.n, c.kind, c.who, c.sec, c.extra), position('doc:other' IN a.keys) = 0, a.keys
  FROM calls c JOIN after a USING (n);
INSERT INTO results
SELECT 'jit off: ' || f, coalesce((SELECT 'jit=off' = ANY (p.proconfig) FROM pg_proc p WHERE p.oid = f::regprocedure), false), 'proconfig'
  FROM unnest(ARRAY['public.et_bundles(json,refcursor)', 'public.et_bundledetail(json,refcursor)',
                    'public.et_bundle_search(json,refcursor)', 'elastic.et_bundles(json,refcursor)']) f;

\pset footer off
SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, CASE WHEN ok THEN '' ELSE detail END AS detail FROM results ORDER BY ok, name;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM results \gset
\echo == :passed passed, :failed failed
DO $end$
BEGIN
  IF (SELECT count(*) FROM results WHERE NOT ok) > 0 THEN
    RAISE EXCEPTION 'S2 listing test: % check(s) failed', (SELECT count(*) FROM results WHERE NOT ok);
  END IF;
END $end$;
