-- =====================================================================================================================
-- TEST for dev_etabella_tech_uuid_2026-12-16_xsec_xsb1_admin_move_tree.sql (finding XS-B1: Admin Move of a folder that
-- has sub-folders, to a place where its parent changes, failed with SQLSTATE 27000 "tuple to be updated was already
-- modified by an operation triggered by the current command"). Scratch databases only (etabella_scratch_xsec*), which
-- carry production's folder triggers (fn_bundle_parent_move, fn_bundle_filecount_bd_change) and count columns.
-- Everything is rolled back. One PASS / FAIL line per case; stops on any FAIL.
--
-- Case ids: XB1-0 (seed is consistent), XB1-1..XB1-8, XB1-9 (hides follow the move). Every case also checks that nHierarchyDepth, nFileCount and
-- nFileCountDescendant of every folder equal a full recount (pg_temp.bad_counts() = 0).
-- Seed (section MB shared, CB private of user 0a..01, CO shared):
--   MB: A fb..01 > A1 fb..02 > A1a fb..03 ; B fb..04 (top)       documents: dA (A), dA1 (A1), dA1a-1/-2 (A1a), dB (B)
--   CB: P1 fb..11 (top) ; L fb..21 = stray private folder inside A  documents: dP1 (P1), dL (L)
--   CO: Q fb..31 (top)
-- =====================================================================================================================
\set ON_ERROR_STOP on
\pset pager off
DO $g$ BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_xsec%' THEN
    RAISE EXCEPTION 'Test database only (etabella_scratch_xsec*); refused on "%".', current_database();
  END IF;
END $g$;
SET search_path = sym, public;
BEGIN;
CREATE TEMP TABLE xb1_result (id text PRIMARY KEY, ok boolean NOT NULL, info text) ON COMMIT DROP;

-- Folders whose stored depth / counts differ from a full recount (any section, by parent link).
CREATE FUNCTION pg_temp.bad_counts() RETURNS bigint LANGUAGE sql AS $f$
  WITH RECURSIVE anc(id, cur, n) AS (
    SELECT b."nBundleid", b."nParentBundleid", 0 FROM public."BundleMaster" b
    UNION ALL
    SELECT a.id, p."nParentBundleid", a.n + 1 FROM anc a JOIN public."BundleMaster" p ON p."nBundleid" = a.cur WHERE a.n < 100
  ), dep AS (SELECT id, n AS d FROM anc WHERE cur IS NULL),
  live AS (SELECT "nBundleid" AS id, count(*) AS n FROM public."BundleDetail" WHERE "cStatus" = 'C' AND "nBundleid" IS NOT NULL GROUP BY 1),
  sub(top, id) AS (
    SELECT b."nBundleid", b."nBundleid" FROM public."BundleMaster" b
    UNION
    SELECT s.top, c."nBundleid" FROM public."BundleMaster" c JOIN sub s ON c."nParentBundleid" = s.id
  ), want AS (
    SELECT b."nBundleid" AS id, dep.d,
           COALESCE((SELECT n FROM live WHERE live.id = b."nBundleid"), 0) AS fc,
           COALESCE((SELECT sum(l.n) FROM sub s JOIN live l ON l.id = s.id WHERE s.top = b."nBundleid"), 0) AS fcd
      FROM public."BundleMaster" b JOIN dep ON dep.id = b."nBundleid"
  )
  SELECT count(*) FROM public."BundleMaster" b JOIN want w ON w.id = b."nBundleid"
   WHERE b."nHierarchyDepth" <> w.d OR b."nFileCount" <> w.fc OR b."nFileCountDescendant" <> w.fcd;
$f$;

-- Admin Move as the admin of case 0c..01; raises when the procedure refuses (msg <> 1).
CREATE FUNCTION pg_temp.move(p_folders text, p_to_sec text, p_to_folder text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record;
BEGIN
  c := public.et_admin_move_bundles(json_build_object(
         'nMasterid', '0a000000-0000-4000-8000-000000000001', 'nCaseid', '0c000000-0000-4000-8000-000000000001',
         'nToSectionid', p_to_sec, 'nToBundleid', p_to_folder, 'jFolders', p_folders::json, 'jFiles', '[]'::json), 'xb1_cur');
  FETCH c INTO r;
  CLOSE c;
  IF r.msg IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION USING ERRCODE = 'XS003', MESSAGE = 'Admin Move refused: ' || COALESCE(r.value, '?');
  END IF;
END $f$;

-- Run p_op (fires the deferred section guard), then p_check must answer true. Undone afterwards.
CREATE FUNCTION pg_temp.allowed(p_id text, p_op text, p_check text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE v_state text; v_msg text; v_ok boolean;
BEGIN
  BEGIN
    SET CONSTRAINTS ALL DEFERRED;
    EXECUTE p_op;
    SET CONSTRAINTS ALL IMMEDIATE;
    EXECUTE p_check INTO v_ok;
    IF v_ok IS NOT TRUE THEN RAISE EXCEPTION USING ERRCODE = 'XS002', MESSAGE = 'check answered false'; END IF;
    IF pg_temp.bad_counts() <> 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'XS004', MESSAGE = format('%s folders differ from a full recount', pg_temp.bad_counts());
    END IF;
    RAISE EXCEPTION USING ERRCODE = 'XS000', MESSAGE = 'ok';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  INSERT INTO xb1_result VALUES (p_id, v_state = 'XS000', format('[%s] %s', v_state, v_msg));
END $f$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Seed (written with triggers off, then every depth and count set to a full recount, as production is)
-- ---------------------------------------------------------------------------------------------------------------------
SET LOCAL session_replication_role = replica;
INSERT INTO public."UserMaster" ("nUserid", "cEmail", "cStatus", "isAdmin")
VALUES ('0a000000-0000-4000-8000-000000000001', 'xb1-admin@example.invalid', 'A', true);
INSERT INTO public."SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype", "nUserid") VALUES
  ('5e000000-0000-4000-8000-000000000001', '0c000000-0000-4000-8000-000000000001', 'XB1 Master Bundle', 'MB', NULL),
  ('5e000000-0000-4000-8000-000000000002', '0c000000-0000-4000-8000-000000000001', 'XB1 Private', 'CB', '0a000000-0000-4000-8000-000000000001'),
  ('5e000000-0000-4000-8000-000000000004', '0c000000-0000-4000-8000-000000000001', 'XB1 CO', 'CO', NULL);
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid") VALUES
  ('fb000000-0000-4000-8000-000000000001', '5e000000-0000-4000-8000-000000000001', 'XB1 A', NULL),
  ('fb000000-0000-4000-8000-000000000002', '5e000000-0000-4000-8000-000000000001', 'XB1 A1', 'fb000000-0000-4000-8000-000000000001'),
  ('fb000000-0000-4000-8000-000000000003', '5e000000-0000-4000-8000-000000000001', 'XB1 A1a', 'fb000000-0000-4000-8000-000000000002'),
  ('fb000000-0000-4000-8000-000000000004', '5e000000-0000-4000-8000-000000000001', 'XB1 B', NULL),
  ('fb000000-0000-4000-8000-000000000011', '5e000000-0000-4000-8000-000000000002', 'XB1 P1', NULL),
  ('fb000000-0000-4000-8000-000000000021', '5e000000-0000-4000-8000-000000000002', 'XB1 Legacy', 'fb000000-0000-4000-8000-000000000001'),
  ('fb000000-0000-4000-8000-000000000031', '5e000000-0000-4000-8000-000000000004', 'XB1 Q', NULL);
INSERT INTO public."BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cPath", "cStatus") VALUES
  ('db000000-0000-4000-8000-000000000001', 'fb000000-0000-4000-8000-000000000001', '5e000000-0000-4000-8000-000000000001', 'dA.pdf', 'doc/xb1/a.pdf', 'C'),
  ('db000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000002', '5e000000-0000-4000-8000-000000000001', 'dA1.pdf', 'doc/xb1/a1.pdf', 'C'),
  ('db000000-0000-4000-8000-000000000003', 'fb000000-0000-4000-8000-000000000003', '5e000000-0000-4000-8000-000000000001', 'dA1a-1.pdf', 'doc/xb1/a1a1.pdf', 'C'),
  ('db000000-0000-4000-8000-000000000004', 'fb000000-0000-4000-8000-000000000003', '5e000000-0000-4000-8000-000000000001', 'dA1a-2.pdf', 'doc/xb1/a1a2.pdf', 'C'),
  ('db000000-0000-4000-8000-000000000005', 'fb000000-0000-4000-8000-000000000004', '5e000000-0000-4000-8000-000000000001', 'dB.pdf', 'doc/xb1/b.pdf', 'C'),
  ('db000000-0000-4000-8000-000000000011', 'fb000000-0000-4000-8000-000000000011', '5e000000-0000-4000-8000-000000000002', 'dP1.pdf', 'doc/xb1/p1.pdf', 'C'),
  ('db000000-0000-4000-8000-000000000021', 'fb000000-0000-4000-8000-000000000021', '5e000000-0000-4000-8000-000000000002', 'dL.pdf', 'doc/xb1/l.pdf', 'C');
WITH RECURSIVE anc(id, cur, n) AS (
  SELECT b."nBundleid", b."nParentBundleid", 0 FROM public."BundleMaster" b
  UNION ALL
  SELECT a.id, p."nParentBundleid", a.n + 1 FROM anc a JOIN public."BundleMaster" p ON p."nBundleid" = a.cur WHERE a.n < 100
), dep AS (SELECT id, n AS d FROM anc WHERE cur IS NULL),
live AS (SELECT "nBundleid" AS id, count(*) AS n FROM public."BundleDetail" WHERE "cStatus" = 'C' AND "nBundleid" IS NOT NULL GROUP BY 1),
sub(top, id) AS (
  SELECT b."nBundleid", b."nBundleid" FROM public."BundleMaster" b
  UNION
  SELECT s.top, c."nBundleid" FROM public."BundleMaster" c JOIN sub s ON c."nParentBundleid" = s.id
)
UPDATE public."BundleMaster" b
   SET "nHierarchyDepth" = dep.d,
       "nFileCount" = COALESCE((SELECT n FROM live WHERE live.id = b."nBundleid"), 0),
       "nFileCountDescendant" = COALESCE((SELECT sum(l.n) FROM sub s JOIN live l ON l.id = s.id WHERE s.top = b."nBundleid"), 0)
  FROM dep WHERE dep.id = b."nBundleid";
SET LOCAL session_replication_role = origin;
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
CREATE TEMP TABLE xb1_seed ON COMMIT DROP AS
  SELECT "nBundleid", "nSectionid", "nParentBundleid", "nHierarchyDepth", "nFileCount", "nFileCountDescendant" FROM public."BundleMaster";
CREATE TEMP TABLE xb1_seed_docs ON COMMIT DROP AS SELECT "nBundledetailid", "nBundleid", "nSectionid" FROM public."BundleDetail";

-- folder fb..NN in a short form for the checks
CREATE FUNCTION pg_temp.f(p_n text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $f$ SELECT ('fb000000-0000-4000-8000-0000000000' || p_n)::uuid $f$;
CREATE FUNCTION pg_temp.at(p_n text, p_parent text, p_sec text, p_depth int) RETURNS boolean LANGUAGE sql AS $f$
  SELECT EXISTS (SELECT 1 FROM public."BundleMaster" WHERE "nBundleid" = pg_temp.f(p_n)
                    AND "nParentBundleid" IS NOT DISTINCT FROM (CASE WHEN p_parent IS NULL THEN NULL ELSE pg_temp.f(p_parent) END)
                    AND "nSectionid" = ('5e000000-0000-4000-8000-0000000000' || p_sec)::uuid AND "nHierarchyDepth" = p_depth)
$f$;

SELECT pg_temp.allowed('XB1-0 seed: every depth and count equals a full recount', 'SELECT 1', 'SELECT true');

-- ---------------------------------------------------------------------------------------------------------------------
-- Admin Move of folders that have sub-folders, to places where their parent changes
-- ---------------------------------------------------------------------------------------------------------------------
SELECT pg_temp.allowed('XB1-1 Admin Move of a folder with a sub-folder into another folder of its section',
  $op$SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000002"]', '5e000000-0000-4000-8000-000000000001', 'fb000000-0000-4000-8000-000000000004')$op$,
  $c$SELECT pg_temp.at('02', '04', '01', 1) AND pg_temp.at('03', '02', '01', 2)$c$);
SELECT pg_temp.allowed('XB1-2 Admin Move of a nested folder with a sub-folder to the top of its section',
  $op$SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000002"]', '5e000000-0000-4000-8000-000000000001', NULL)$op$,
  $c$SELECT pg_temp.at('02', NULL, '01', 0) AND pg_temp.at('03', '02', '01', 1)$c$);
SELECT pg_temp.allowed('XB1-3 Admin Move of a 3-level folder (holding a stray private folder) into a private folder',
  $op$SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000001"]', '5e000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000011')$op$,
  $c$SELECT pg_temp.at('01', '11', '02', 1) AND pg_temp.at('02', '01', '02', 2) AND pg_temp.at('03', '02', '02', 3)
        AND pg_temp.at('21', '01', '02', 2)
        AND (SELECT count(*) FROM public."BundleDetail" WHERE "nSectionid" = '5e000000-0000-4000-8000-000000000002') = 6$c$);
SELECT pg_temp.allowed('XB1-4 Admin Move of a nested folder with a sub-folder into a folder of another shared section',
  $op$SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000002"]', '5e000000-0000-4000-8000-000000000004', 'fb000000-0000-4000-8000-000000000031')$op$,
  $c$SELECT pg_temp.at('02', '31', '04', 1) AND pg_temp.at('03', '02', '04', 2)
        AND (SELECT count(*) FROM public."BundleDetail" WHERE "nSectionid" = '5e000000-0000-4000-8000-000000000004') = 3$c$);
SELECT pg_temp.allowed('XB1-5 Admin Move of a folder and its stray private sub-folder picked together, into a folder',
  $op$SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000001", "fb000000-0000-4000-8000-000000000021"]', '5e000000-0000-4000-8000-000000000001', 'fb000000-0000-4000-8000-000000000004')$op$,
  $c$SELECT pg_temp.at('01', '04', '01', 1) AND pg_temp.at('02', '01', '01', 2) AND pg_temp.at('03', '02', '01', 3)
        AND pg_temp.at('21', '04', '01', 1)
        AND (SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000001' FROM public."BundleDetail" WHERE "nBundledetailid" = 'db000000-0000-4000-8000-000000000021')$c$);
SELECT pg_temp.allowed('XB1-6 Admin Move of a folder with a sub-folder into another section, then Undo (moved back): all as before',
  $op$SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000002"]', '5e000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000011');
      SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000002"]', '5e000000-0000-4000-8000-000000000001', 'fb000000-0000-4000-8000-000000000001')$op$,
  $c$SELECT NOT EXISTS (SELECT "nBundleid", "nSectionid", "nParentBundleid", "nHierarchyDepth", "nFileCount", "nFileCountDescendant" FROM public."BundleMaster"
                        EXCEPT SELECT * FROM xb1_seed)
        AND NOT EXISTS (SELECT "nBundledetailid", "nBundleid", "nSectionid" FROM public."BundleDetail" EXCEPT SELECT * FROM xb1_seed_docs)$c$);
SELECT pg_temp.allowed('XB1-7 Admin Move of two folders (one with a sub-folder) together into a folder of another section',
  $op$SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000002", "fb000000-0000-4000-8000-000000000004"]', '5e000000-0000-4000-8000-000000000004', 'fb000000-0000-4000-8000-000000000031')$op$,
  $c$SELECT pg_temp.at('02', '31', '04', 1) AND pg_temp.at('03', '02', '04', 2) AND pg_temp.at('04', '31', '04', 1)$c$);
SELECT pg_temp.allowed('XB1-8 Admin Move of a folder without sub-folders into another folder (worked before; unchanged)',
  $op$SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000003"]', '5e000000-0000-4000-8000-000000000001', 'fb000000-0000-4000-8000-000000000004')$op$,
  $c$SELECT pg_temp.at('03', '04', '01', 1) AND pg_temp.at('02', '01', '01', 1)$c$);
SELECT pg_temp.allowed('XB1-9 hides follow the move: users hidden from the folder left (A) or the destination (B) stay hidden from the moved folder and its sub-folder, nobody else',
  $op$INSERT INTO public."BMPermission" ("nUserid", "nBundleid") VALUES
        ('0a000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000001'),
        ('0a000000-0000-4000-8000-000000000003', 'fb000000-0000-4000-8000-000000000004');
      SELECT pg_temp.move('["fb000000-0000-4000-8000-000000000002"]', '5e000000-0000-4000-8000-000000000001', 'fb000000-0000-4000-8000-000000000004')$op$,
  $c$SELECT pg_temp.at('02', '04', '01', 1) AND pg_temp.at('03', '02', '01', 2)
        AND (SELECT array_agg(right("nUserid"::text, 2) || '>' || right("nBundleid"::text, 2) ORDER BY "nUserid", "nBundleid")
               FROM public."BMPermission" WHERE "nBundleid" IN ('fb000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000003'))
            = ARRAY['02>02', '02>03', '03>02', '03>03']$c$);

SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, id, CASE WHEN ok THEN '' ELSE info END AS got FROM xb1_result ORDER BY id;
DO $t$ DECLARE n int; BEGIN
  SELECT count(*) INTO n FROM xb1_result WHERE NOT ok;
  IF n > 0 THEN RAISE EXCEPTION '% of % cases FAIL', n, (SELECT count(*) FROM xb1_result); END IF;
  RAISE NOTICE 'ALL % cases PASS', (SELECT count(*) FROM xb1_result);
END $t$;
ROLLBACK;
