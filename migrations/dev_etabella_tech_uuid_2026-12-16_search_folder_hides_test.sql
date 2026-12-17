-- Test of dev_etabella_tech_uuid_2026-12-16_search_folder_hides.sql (finding S2: Evidence search ignored folder hides,
-- file hides and private sections). Runs ONLY in a new database whose name starts with etabella_scratch_s2_r and whose
-- tables are empty: a schema-only copy of the isolated stack's database, for example
--   createdb etabella_scratch_s2_r1 && pg_restore -s -d etabella_scratch_s2_r1 <a directory dump of etabella>
--   psql -d etabella_scratch_s2_r1 -v migration=<the migration> -f <this file>          (GREEN: every check PASS)
--   psql -d etabella_scratch_s2_r2 -f <this file>                                        (RED: today's body, checks FAIL)
-- It loads a small fixture (one case, fixed ids starting 5e2), records every call with the body in place, applies the
-- migration when -v migration is given, records the same calls again and checks them. Each check prints PASS or FAIL;
-- the run ends with an error when any check failed. Nothing outside the fixture is read or written.
--
-- Fixture (case K, Master Bundle MB shared; CBA = A's private core bundle; CBB = B's private core bundle):
--   MB  TOP "Zebra Top folder" (hidden from A and from super admin S: own BMPermission rows)
--         SUB "Zebra Sub folder" (hidden from A: own row, as the 2.0 hide wrote it)
--           LATER "Zebra Later folder" (made after the hide: NO row of its own)
--       VIS "Zebra Visible"  >  VISSUB "Zebra Visible sub"
--       LX "Zebra Loop X" <-> LY "Zebra Loop Y" (each other's parent; A hides LX)
--       documents: top (TOP), sub (SUB), later (LATER, dated 2015-05-05), vis + fh (VIS; fh is file-hidden from A and S),
--                  loop (LY), root (no folder)
--   CBA folder CA1; A assigned "sub" (hidden) and "vis" into it
--   CBB folder CB1 > CB1S "Zebra private sub"; document priv in CB1. D has a section share of CBB, F a folder share of
--       CB1 with no section (production has both shapes in BDShare).
--   Users: A (hides), B (owns CBB), C (no hides), D and F (shares), S (super admin with hides).
\set ON_ERROR_STOP 1
SET client_min_messages = warning;
SET statement_timeout = '20s';

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s2\_r%' THEN
    RAISE EXCEPTION 'This test runs only in a new database whose name starts with etabella_scratch_s2_r, not "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM "BundleMaster") OR EXISTS (SELECT 1 FROM "BundleDetail") OR EXISTS (SELECT 1 FROM "UserMaster") THEN
    RAISE EXCEPTION '% is not empty: use a new schema-only copy.', current_database();
  END IF;
END $guard$;

-- ===== fixture (sym triggers off: this is a throwaway copy) =====
SET session_replication_role = replica;
INSERT INTO "UserMaster" ("nUserid", "isAdmin") VALUES
  ('5e200000-0000-4000-8000-00000000000a', false), ('5e200000-0000-4000-8000-00000000000b', false),
  ('5e200000-0000-4000-8000-00000000000c', false), ('5e200000-0000-4000-8000-00000000000d', false),
  ('5e200000-0000-4000-8000-00000000000f', false), ('5e200000-0000-4000-8000-000000000005', true);
INSERT INTO "SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype", "nUserid") VALUES
  ('5e250000-0000-4000-8000-000000000001', '5e2c0000-0000-4000-8000-000000000001', 'Master Bundle', 'MB', NULL),
  ('5e250000-0000-4000-8000-00000000000a', '5e2c0000-0000-4000-8000-000000000001', 'My bundle', 'CB', '5e200000-0000-4000-8000-00000000000a'),
  ('5e250000-0000-4000-8000-00000000000b', '5e2c0000-0000-4000-8000-000000000001', 'My bundle', 'CB', '5e200000-0000-4000-8000-00000000000b');
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundletag", "cBundlename") VALUES
  ('5e2b0000-0000-4000-8000-000000000001', '5e250000-0000-4000-8000-000000000001', NULL, 'A', 'Zebra Top folder'),
  ('5e2b0000-0000-4000-8000-000000000002', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000001', 'A.1', 'Zebra Sub folder'),
  ('5e2b0000-0000-4000-8000-000000000003', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000002', 'A.1.1', 'Zebra Later folder'),
  ('5e2b0000-0000-4000-8000-000000000004', '5e250000-0000-4000-8000-000000000001', NULL, 'B', 'Zebra Visible'),
  ('5e2b0000-0000-4000-8000-000000000005', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'B.1', 'Zebra Visible sub'),
  ('5e2b0000-0000-4000-8000-000000000006', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000007', 'L', 'Zebra Loop X'),
  ('5e2b0000-0000-4000-8000-000000000007', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000006', 'L.1', 'Zebra Loop Y'),
  ('5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', NULL, 'CA', 'A core'),
  ('5e2b0000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', NULL, 'P', 'B private'),
  ('5e2b0000-0000-4000-8000-00000000000c', '5e250000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-00000000000b', 'P.1', 'Zebra private sub');
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cFilename", "cTab", "cExhibitno", "dIntrestDt", "cStatus", "cFiletype", "cPage") VALUES
  ('5e2d0000-0000-4000-8000-000000000001', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000001', 'Zebra top.pdf', 'Z1', 'Z-001', NULL, 'C', 'pdf', '1-2'),
  ('5e2d0000-0000-4000-8000-000000000002', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000002', 'Zebra sub.pdf', 'Z1.1', NULL, NULL, 'C', 'pdf', '3-4'),
  ('5e2d0000-0000-4000-8000-000000000003', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000003', 'Zebra later.pdf', 'Z1.1.1', NULL, '2015-05-05', 'C', 'pdf', '5-6'),
  ('5e2d0000-0000-4000-8000-000000000004', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'Zebra visible.pdf', 'Z2', 'Z-002', NULL, 'C', 'pdf', '7-8'),
  ('5e2d0000-0000-4000-8000-000000000005', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'Zebra filehide.pdf', 'Z3', NULL, NULL, 'C', 'pdf', '9'),
  ('5e2d0000-0000-4000-8000-000000000006', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000007', 'Zebra loop.pdf', 'Z4', NULL, NULL, 'C', 'pdf', '10'),
  ('5e2d0000-0000-4000-8000-000000000007', '5e250000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-00000000000b', 'Zebra private.pdf', 'P1', NULL, NULL, 'C', 'pdf', '1'),
  ('5e2d0000-0000-4000-8000-000000000008', '5e250000-0000-4000-8000-000000000001', NULL, 'Zebra rootdoc.pdf', 'Z0', NULL, NULL, 'C', 'pdf', '11');
INSERT INTO "BMPermission" ("nUserid", "nBundleid") VALUES
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000001'),
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000002'),
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000006'),
  ('5e200000-0000-4000-8000-000000000005', '5e2b0000-0000-4000-8000-000000000001');
INSERT INTO "BDPermission" ("nUserid", "nBundledetailid") VALUES
  ('5e200000-0000-4000-8000-00000000000a', '5e2d0000-0000-4000-8000-000000000005'),
  ('5e200000-0000-4000-8000-000000000005', '5e2d0000-0000-4000-8000-000000000005');
INSERT INTO "BDAssignment" ("nBundledetailid", "nBundleid", "nSectionid", "nUserid") VALUES
  ('5e2d0000-0000-4000-8000-000000000002', '5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', '5e200000-0000-4000-8000-00000000000a'),
  ('5e2d0000-0000-4000-8000-000000000004', '5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', '5e200000-0000-4000-8000-00000000000a');
INSERT INTO "BDShare" ("nUserid", "nMasterid", "nSectionid", "nBundleid", "nBundledetailid") VALUES
  ('5e200000-0000-4000-8000-00000000000d', '5e200000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', NULL, NULL),
  ('5e200000-0000-4000-8000-00000000000f', '5e200000-0000-4000-8000-00000000000b', NULL, '5e2b0000-0000-4000-8000-00000000000b', NULL);
SET session_replication_role = origin;

-- ===== call helpers =====
CREATE TEMP TABLE ids(k text PRIMARY KEY, id uuid);
INSERT INTO ids VALUES
 ('A','5e200000-0000-4000-8000-00000000000a'),('B','5e200000-0000-4000-8000-00000000000b'),('C','5e200000-0000-4000-8000-00000000000c'),
 ('D','5e200000-0000-4000-8000-00000000000d'),('F','5e200000-0000-4000-8000-00000000000f'),('S','5e200000-0000-4000-8000-000000000005'),
 ('MB','5e250000-0000-4000-8000-000000000001'),('CBA','5e250000-0000-4000-8000-00000000000a'),('CBB','5e250000-0000-4000-8000-00000000000b'),
 ('TOP','5e2b0000-0000-4000-8000-000000000001'),('SUB','5e2b0000-0000-4000-8000-000000000002'),('LATER','5e2b0000-0000-4000-8000-000000000003'),
 ('VIS','5e2b0000-0000-4000-8000-000000000004'),('VISSUB','5e2b0000-0000-4000-8000-000000000005'),('LX','5e2b0000-0000-4000-8000-000000000006'),
 ('LY','5e2b0000-0000-4000-8000-000000000007'),('CA1','5e2b0000-0000-4000-8000-00000000000a'),('CB1','5e2b0000-0000-4000-8000-00000000000b'),
 ('CB1S','5e2b0000-0000-4000-8000-00000000000c'),
 ('top','5e2d0000-0000-4000-8000-000000000001'),('sub','5e2d0000-0000-4000-8000-000000000002'),('later','5e2d0000-0000-4000-8000-000000000003'),
 ('vis','5e2d0000-0000-4000-8000-000000000004'),('fh','5e2d0000-0000-4000-8000-000000000005'),('loop','5e2d0000-0000-4000-8000-000000000006'),
 ('priv','5e2d0000-0000-4000-8000-000000000007'),('root','5e2d0000-0000-4000-8000-000000000008');
CREATE FUNCTION pg_temp.i(k text) RETURNS uuid LANGUAGE sql STABLE AS $f$ SELECT id FROM ids WHERE ids.k = $1 $f$;
CREATE FUNCTION pg_temp.k(u uuid) RETURNS text LANGUAGE sql STABLE AS $f$ SELECT coalesce((SELECT ids.k FROM ids WHERE ids.id = $1), '?') $f$;
-- One search call: who (fixture key), which section (key), extra keys (JSON; text values may name fixture keys as {KEY}).
CREATE FUNCTION pg_temp.q(who text, sec text, extra text) RETURNS json LANGUAGE plpgsql STABLE AS $f$
DECLARE x text := extra; r record;
BEGIN
  FOR r IN SELECT ids.k, ids.id FROM ids ORDER BY length(ids.k) DESC LOOP x := replace(x, '{' || r.k || '}', r.id::text); END LOOP;
  RETURN (jsonb_build_object('nSectionid', pg_temp.i(sec), 'nMasterid', pg_temp.i(who), 'nUserid', pg_temp.i(who), 'pageNumber', 1,
          'cFiletype', 'ALL', 'cSortby', 'cTab', 'cSorttype', 'ASC', 'searchName', 'C', 'contentType', 'All', 'cSearch', 'Zebra')
          || x::jsonb)::json;
END $f$;
-- The rows of one call as fixture keys ("doc:vis" / "dir:VISSUB"), sorted, plus nResultTotal and a fingerprint of the whole answer.
CREATE FUNCTION pg_temp.run(p json, OUT keys text, OUT total int, OUT nrows int, OUT fp text) LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; acc text := ''; ks text[] := '{}';
BEGIN
  nrows := 0;
  SELECT x INTO c FROM public.et_bundledetail_search(p, 's2c') x;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND;
    acc := acc || r::text || E'\n'; nrows := nrows + 1; total := r."nResultTotal";
    ks := ks || CASE WHEN r."nBundledetailid" IS NULL THEN 'dir:' || pg_temp.k(r."nBundleid") ELSE 'doc:' || pg_temp.k(r."nBundledetailid") END;
  END LOOP;
  CLOSE c;
  keys := (SELECT coalesce(string_agg(x, ',' ORDER BY x), '') FROM unnest(ks) x);
  total := coalesce(total, 0);
  fp := md5(acc);
END $f$;

CREATE TEMP TABLE calls(n int PRIMARY KEY, who text, sec text, extra text, want text, parity boolean);
-- want = the fixture keys the FIXED body must answer (sorted); parity = today's answer must stay byte-identical.
INSERT INTO calls VALUES
 -- the All search ("contains") in the Master Bundle
 ( 1,'A','MB','{}',                 'dir:VISSUB,doc:root,doc:vis', false),
 ( 2,'C','MB','{}',                 'dir:LATER,dir:LX,dir:LY,dir:SUB,dir:VISSUB,doc:fh,doc:later,doc:loop,doc:root,doc:sub,doc:top,doc:vis', true),
 ( 3,'S','MB','{}',                 'dir:LATER,dir:LX,dir:LY,dir:SUB,dir:VISSUB,doc:later,doc:loop,doc:root,doc:sub,doc:top,doc:vis', false),
 -- starts with / exact / one column
 ( 4,'A','MB','{"searchName":"S","cSearch":"zebra"}', 'dir:VISSUB,doc:root,doc:vis', false),
 ( 5,'C','MB','{"searchName":"S","cSearch":"zebra"}', 'dir:LATER,dir:LX,dir:LY,dir:SUB,dir:VISSUB,doc:fh,doc:later,doc:loop,doc:root,doc:sub,doc:top,doc:vis', true),
 ( 6,'A','MB','{"searchName":"E","cSearch":"Zebra top.pdf"}', '', false),
 ( 7,'C','MB','{"searchName":"E","cSearch":"Zebra top.pdf"}', 'doc:top', true),
 ( 8,'A','MB','{"contentType":"cTab","cSearch":"Z1"}', '', false),
 ( 9,'C','MB','{"contentType":"cTab","cSearch":"Z1"}', 'doc:later,doc:sub,doc:top', true),
 (10,'A','MB','{"contentType":"cBundletag","cSearch":"A"}', '', false),
 -- exhibit number without separators, Advanced Search fields, dates (2026-12-15 keys)
 (11,'A','MB','{"cSearch":"z001"}', '', false),
 (12,'C','MB','{"cSearch":"z001"}', 'doc:top', true),
 (13,'A','MB','{"cSearch":"","cFields":"{\"cTab\":\"Z1\"}"}', '', false),
 (14,'C','MB','{"cSearch":"","cFields":"{\"cTab\":\"Z1\"}"}', 'doc:later,doc:sub,doc:top', true),
 (15,'A','MB','{"cSearch":"","dFrom":"2015-01-01","dTo":"2015-12-31"}', '', false),
 (16,'C','MB','{"cSearch":"","dFrom":"2015-01-01","dTo":"2015-12-31"}', 'doc:later', true),
 -- in this folder (T) / this folder and below (S)
 (17,'A','MB','{"jFilter":"{\"cLocation\":\"T\",\"nBundleid\":\"{SUB}\"}"}', '', false),
 (18,'C','MB','{"jFilter":"{\"cLocation\":\"T\",\"nBundleid\":\"{SUB}\"}"}', 'dir:LATER,doc:sub', true),
 (19,'A','MB','{"jFilter":"{\"cLocation\":\"S\",\"nBundleid\":\"{TOP}\"}"}', '', false),
 (20,'C','MB','{"jFilter":"{\"cLocation\":\"S\",\"nBundleid\":\"{TOP}\"}"}', 'dir:LATER,dir:SUB,doc:later,doc:sub,doc:top', true),
 (21,'A','MB','{"jFilter":"{\"cLocation\":\"S\",\"nBundleid\":\"{VIS}\"}"}', 'dir:VISSUB,doc:vis', false),
 (22,'C','MB','{"jFilter":"{\"cLocation\":\"S\",\"nBundleid\":\"{VIS}\"}"}', 'dir:VISSUB,doc:fh,doc:vis', true),
 -- a folder found by the folder-name search (searchedBundles) inside a hidden folder
 (23,'A','MB','{"cSearch":"qqnomatch","nBundleid":"{TOP}","jFilter":"{\"cLocation\":\"T\",\"nBundleid\":\"{TOP}\",\"searchedBundles\":\"[\\\"{LATER}\\\"]\"}"}', '', false),
 (24,'C','MB','{"cSearch":"qqnomatch","nBundleid":"{TOP}","jFilter":"{\"cLocation\":\"T\",\"nBundleid\":\"{TOP}\",\"searchedBundles\":\"[\\\"{LATER}\\\"]\"}"}', 'dir:SUB', true),
 -- documents assigned into A's core bundle: the one from a hidden folder is hidden there too (D3)
 (25,'A','CBA','{}', 'doc:vis', false),
 -- private sections (D4): own, shared by section, shared by folder with no section, super admin; others get nothing
 (26,'C','CBA','{}', '', false),
 (27,'B','CBB','{}', 'dir:CB1S,doc:priv', true),
 (28,'D','CBB','{}', 'dir:CB1S,doc:priv', true),
 (29,'F','CBB','{}', 'dir:CB1S,doc:priv', true),
 (30,'S','CBB','{}', 'dir:CB1S,doc:priv', true),
 (31,'A','CBB','{}', '', false),
 (32,'C','CBB','{}', '', false),
 -- C in the Master Bundle, the other sort orders and a second page (unchanged)
 (33,'C','MB','{"cSortby":"cName","cSorttype":"DESC"}', 'dir:LATER,dir:LX,dir:LY,dir:SUB,dir:VISSUB,doc:fh,doc:later,doc:loop,doc:root,doc:sub,doc:top,doc:vis', true),
 (34,'C','MB','{"pageNumber":2}', '', true);

CREATE TEMP TABLE before AS SELECT c.n, r.* FROM calls c, LATERAL pg_temp.run(pg_temp.q(c.who, c.sec, c.extra)) r;

\if :{?migration}
\echo == applying :migration
\i :migration
\else
\echo == no -v migration: checking the body in place (RED run)
\endif

SET statement_timeout = '20s';
CREATE TEMP TABLE after AS SELECT c.n, r.* FROM calls c, LATERAL pg_temp.run(pg_temp.q(c.who, c.sec, c.extra)) r;

CREATE TEMP TABLE results(name text, ok boolean, detail text);
INSERT INTO results
SELECT format('call %s %s in %s %s', c.n, c.who, c.sec, c.extra), a.keys = c.want AND a.total = a.nrows,
       format('got [%s] total %s rows %s; want [%s]', a.keys, a.total, a.nrows, c.want)
  FROM calls c JOIN after a USING (n);
INSERT INTO results
SELECT format('parity %s %s in %s', c.n, c.who, c.sec), b.fp = a.fp, format('before %s %s / after %s %s', b.nrows, b.fp, a.nrows, a.fp)
  FROM calls c JOIN before b USING (n) JOIN after a USING (n) WHERE c.parity;
-- a member with hides only ever loses rows: every row after was there before
INSERT INTO results
SELECT format('only removals %s %s in %s', c.n, c.who, c.sec),
       NOT EXISTS (SELECT 1 FROM unnest(string_to_array(NULLIF(a.keys, ''), ',')) x WHERE x <> ALL (string_to_array(b.keys, ','))),
       format('before [%s] after [%s]', b.keys, a.keys)
  FROM calls c JOIN before b USING (n) JOIN after a USING (n) WHERE NOT c.parity AND c.who IN ('A', 'C');
-- the helpers themselves (run through EXECUTE: before the migration they do not exist, which is a FAIL, not an error)
CREATE FUNCTION pg_temp.b(sql text) RETURNS boolean LANGUAGE plpgsql AS $f$
DECLARE r boolean;
BEGIN
  EXECUTE sql INTO r;
  RETURN coalesce(r, false);
EXCEPTION WHEN undefined_function THEN
  RETURN false;
END $f$;
INSERT INTO results
SELECT 'hidden folders of A (loop ends, LATER has no row)',
       pg_temp.b($q$SELECT (SELECT string_agg(pg_temp.k(h), ',' ORDER BY pg_temp.k(h)) FROM public.et_hidden_folder_ids(pg_temp.i('A')) h) = 'LATER,LX,LY,SUB,TOP'$q$),
       'et_hidden_folder_ids(A)';
INSERT INTO results
SELECT 'hidden folders of C = none',
       pg_temp.b($q$SELECT NOT EXISTS (SELECT 1 FROM public.et_hidden_folder_ids(pg_temp.i('C')))$q$), 'et_hidden_folder_ids(C)';
INSERT INTO results
SELECT 'section visible: ' || w || ' in ' || s,
       pg_temp.b(format('SELECT public.et_section_visible(pg_temp.i(%L), pg_temp.i(%L)) = %L::boolean', w, s, e)), format('want %s', e)
  FROM (VALUES ('A','MB',true),('C','MB',true),('A','CBA',true),('C','CBA',false),('B','CBB',true),('D','CBB',true),
               ('F','CBB',true),('S','CBB',true),('A','CBB',false),('C','CBB',false)) v(w, s, e);
INSERT INTO results
SELECT 'search body has jit off', coalesce((SELECT 'jit=off' = ANY (p.proconfig) FROM pg_proc p
       WHERE p.oid = 'public.et_bundledetail_search(json,refcursor)'::regprocedure), false), 'proconfig';

\pset footer off
SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, CASE WHEN ok THEN '' ELSE detail END AS detail FROM results ORDER BY ok, name;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM results \gset
\echo == :passed passed, :failed failed
DO $end$
BEGIN
  IF (SELECT count(*) FROM results WHERE NOT ok) > 0 THEN
    RAISE EXCEPTION 'S2 search test: % check(s) failed', (SELECT count(*) FROM results WHERE NOT ok);
  END IF;
END $end$;
