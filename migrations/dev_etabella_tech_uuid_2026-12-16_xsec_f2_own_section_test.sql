-- =====================================================================================================================
-- TEST for dev_etabella_tech_uuid_2026-12-16_xsec_f2_own_section.sql (F2: Admin Move / Admin Copy carry only the
-- folders and documents of the picked folder's own section). Scratch databases only (etabella_scratch_xsec*). Runs with
-- or without the section guard. Everything is rolled back. One PASS / FAIL line per case; stops on any FAIL.
--
-- Case ids: XF2-M1..M5 (Admin Move), XF2-C1..C4 (Admin Copy).
-- Seed: shared Master Bundle folder "Shared F2" f0..04 (section S_MB) holding
--   - its own sub-folder "Shared F2a" f0..06 with document D5 d0..05, and its own document D2 d0..02 (all S_MB);
--   - a stray PRIVATE folder "Legacy 1" f0..21 (S_CB1, private section of user 0a..01) with document D6 d0..06 (S_CB1);
--   - a stray document D3 d0..03 of a private Case Files section (S_CF).
-- The stray rows are written with triggers off, as found on production (2026-12-16: 449 such folder links, 2 such
-- documents). Destination: the top of shared section S_CO, or folder "Private 1" f0..11 (S_CB1).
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
CREATE TEMP TABLE xf2_result (id text PRIMARY KEY, ok boolean NOT NULL, info text) ON COMMIT DROP;

-- Run a call, fire any deferred checks, then p_check must answer true. Undone afterwards.
CREATE FUNCTION pg_temp.check_after(p_id text, p_op text, p_check text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE v_state text; v_msg text; v_ok boolean;
BEGIN
  BEGIN
    SET CONSTRAINTS ALL DEFERRED;
    EXECUTE p_op;
    SET CONSTRAINTS ALL IMMEDIATE;
    EXECUTE p_check INTO v_ok;
    IF v_ok IS NOT TRUE THEN RAISE EXCEPTION USING ERRCODE = 'XS002', MESSAGE = 'check answered false'; END IF;
    RAISE EXCEPTION USING ERRCODE = 'XS000', MESSAGE = 'ok';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  INSERT INTO xf2_result VALUES (p_id, v_state = 'XS000', format('[%s] %s', v_state, v_msg));
END $f$;

-- Admin Move / Admin Copy call text (admin user 0a..01, case 0c..01).
CREATE FUNCTION pg_temp.call(p_fn text, p_to_sec text, p_to_folder text, p_folders text, p_cur text) RETURNS text LANGUAGE sql AS $f$
  SELECT format($q$SELECT public.%s(%L::json, %L)$q$, p_fn,
    json_build_object('nMasterid', '0a000000-0000-4000-8000-000000000001', 'nCaseid', '0c000000-0000-4000-8000-000000000001',
                      'nToSectionid', p_to_sec, 'nToBundleid', p_to_folder, 'jFolders', p_folders::json, 'jFiles', '[]'::json)::text, p_cur);
$f$;

INSERT INTO public."UserMaster" ("nUserid", "cEmail", "cStatus", "isAdmin")
VALUES ('0a000000-0000-4000-8000-000000000001', 'xf2-admin@example.invalid', 'A', true);
INSERT INTO public."SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype", "nUserid") VALUES
  ('5e000000-0000-4000-8000-000000000001', '0c000000-0000-4000-8000-000000000001', 'XF2 Master Bundle', 'MB', NULL),
  ('5e000000-0000-4000-8000-000000000002', '0c000000-0000-4000-8000-000000000001', 'XF2 Private 1', 'CB', '0a000000-0000-4000-8000-000000000001'),
  ('5e000000-0000-4000-8000-000000000004', '0c000000-0000-4000-8000-000000000001', 'XF2 CO', 'CO', NULL),
  ('5e000000-0000-4000-8000-000000000005', '0c000000-0000-4000-8000-000000000001', 'XF2 Case Files', 'CF', '0a000000-0000-4000-8000-000000000001');
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid") VALUES
  ('f0000000-0000-4000-8000-000000000004', '5e000000-0000-4000-8000-000000000001', 'Shared F2', NULL),
  ('f0000000-0000-4000-8000-000000000011', '5e000000-0000-4000-8000-000000000002', 'Private 1', NULL);
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid") VALUES
  ('f0000000-0000-4000-8000-000000000006', '5e000000-0000-4000-8000-000000000001', 'Shared F2a', 'f0000000-0000-4000-8000-000000000004');
INSERT INTO public."BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cPath", "cStatus") VALUES
  ('d0000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000004', '5e000000-0000-4000-8000-000000000001', 'D2.pdf', 'doc/xf2/d2.pdf', 'C'),
  ('d0000000-0000-4000-8000-000000000005', 'f0000000-0000-4000-8000-000000000006', '5e000000-0000-4000-8000-000000000001', 'D5.pdf', 'doc/xf2/d5.pdf', 'C');
SET LOCAL session_replication_role = replica;  -- stray rows, as found on production
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid", "nHierarchyDepth") VALUES
  ('f0000000-0000-4000-8000-000000000021', '5e000000-0000-4000-8000-000000000002', 'Legacy 1', 'f0000000-0000-4000-8000-000000000004', 1);
INSERT INTO public."BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cPath", "cStatus") VALUES
  ('d0000000-0000-4000-8000-000000000003', 'f0000000-0000-4000-8000-000000000004', '5e000000-0000-4000-8000-000000000005', 'D3.pdf', 'doc/xf2/d3.pdf', 'C'),
  ('d0000000-0000-4000-8000-000000000006', 'f0000000-0000-4000-8000-000000000021', '5e000000-0000-4000-8000-000000000002', 'D6.pdf', 'doc/xf2/d6.pdf', 'C');
SET LOCAL session_replication_role = origin;
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

-- ---------------------------------------------------------------------------------------------------------------------
-- Admin Move
-- ---------------------------------------------------------------------------------------------------------------------
SELECT pg_temp.check_after('XF2-M1 Admin Move leaves a stray private sub-folder (and its document) in its own section',
  pg_temp.call('et_admin_move_bundles', '5e000000-0000-4000-8000-000000000004', NULL, '["f0000000-0000-4000-8000-000000000004"]', 'c_m1'),
  $c$SELECT (SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000004' FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004')
       AND (SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000002' AND "nParentBundleid" = 'f0000000-0000-4000-8000-000000000004'
              FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000021')
       AND (SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000002' FROM public."BundleDetail" WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000006')$c$);
SELECT pg_temp.check_after('XF2-M2 Admin Move leaves a stray Case Files document in its own section',
  pg_temp.call('et_admin_move_bundles', '5e000000-0000-4000-8000-000000000004', NULL, '["f0000000-0000-4000-8000-000000000004"]', 'c_m2'),
  $c$SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000005' AND "nBundleid" = 'f0000000-0000-4000-8000-000000000004'
       FROM public."BundleDetail" WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000003'$c$);
SELECT pg_temp.check_after('XF2-M3 Admin Move still takes the folder''s own sub-folders and documents along',
  pg_temp.call('et_admin_move_bundles', '5e000000-0000-4000-8000-000000000004', NULL, '["f0000000-0000-4000-8000-000000000004"]', 'c_m3'),
  $c$SELECT (SELECT count(*) FROM public."BundleMaster" WHERE "nBundleid" IN ('f0000000-0000-4000-8000-000000000004', 'f0000000-0000-4000-8000-000000000006') AND "nSectionid" = '5e000000-0000-4000-8000-000000000004') = 2
       AND (SELECT count(*) FROM public."BundleDetail" WHERE "nBundledetailid" IN ('d0000000-0000-4000-8000-000000000002', 'd0000000-0000-4000-8000-000000000005') AND "nSectionid" = '5e000000-0000-4000-8000-000000000004') = 2$c$);
SELECT pg_temp.check_after('XF2-M4 Admin Move of a stray private folder picked together with its shared parent moves it as its own item',
  pg_temp.call('et_admin_move_bundles', '5e000000-0000-4000-8000-000000000004', NULL, '["f0000000-0000-4000-8000-000000000004", "f0000000-0000-4000-8000-000000000021"]', 'c_m4'),
  $c$SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000004' AND "nParentBundleid" IS NULL
       FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000021'$c$);
SELECT pg_temp.check_after('XF2-M5 Admin Move into a stray sub-folder of the moved folder is still refused by the procedure',
  pg_temp.call('et_admin_move_bundles', '5e000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000021', '["f0000000-0000-4000-8000-000000000004"]', 'c_m5'),
  $c$SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000001' AND "nParentBundleid" IS NULL
       FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$c$);

-- ---------------------------------------------------------------------------------------------------------------------
-- Admin Copy
-- ---------------------------------------------------------------------------------------------------------------------
SELECT pg_temp.check_after('XF2-C1 Admin Copy does not copy a stray private sub-folder',
  pg_temp.call('et_admin_copy_bundles', '5e000000-0000-4000-8000-000000000004', NULL, '["f0000000-0000-4000-8000-000000000004"]', 'c_c1'),
  $c$SELECT (SELECT count(*) FROM public."BundleMaster" WHERE "nSectionid" = '5e000000-0000-4000-8000-000000000004' AND "cBundlename" IN ('Shared F2', 'Shared F2a')) = 2
       AND NOT EXISTS (SELECT 1 FROM public."BundleMaster" WHERE "cBundlename" = 'Legacy 1' AND "nBundleid" <> 'f0000000-0000-4000-8000-000000000021')
       AND NOT EXISTS (SELECT 1 FROM public."BundleDetail" WHERE "cFilename" = 'D6.pdf' AND "nBundledetailid" <> 'd0000000-0000-4000-8000-000000000006')$c$);
SELECT pg_temp.check_after('XF2-C2 Admin Copy does not copy a stray Case Files document, and copies the folder''s own documents',
  pg_temp.call('et_admin_copy_bundles', '5e000000-0000-4000-8000-000000000004', NULL, '["f0000000-0000-4000-8000-000000000004"]', 'c_c2'),
  $c$SELECT NOT EXISTS (SELECT 1 FROM public."BundleDetail" WHERE "cFilename" = 'D3.pdf' AND "nBundledetailid" <> 'd0000000-0000-4000-8000-000000000003')
       AND (SELECT count(*) FROM public."BundleDetail" WHERE "nSectionid" = '5e000000-0000-4000-8000-000000000004' AND "cFilename" IN ('D2.pdf', 'D5.pdf')) = 2$c$);
SELECT pg_temp.check_after('XF2-C3 Admin Copy of a stray private folder picked together with its shared parent copies it as its own item',
  pg_temp.call('et_admin_copy_bundles', '5e000000-0000-4000-8000-000000000004', NULL, '["f0000000-0000-4000-8000-000000000004", "f0000000-0000-4000-8000-000000000021"]', 'c_c3'),
  $c$SELECT EXISTS (SELECT 1 FROM public."BundleMaster" WHERE "cBundlename" = 'Legacy 1' AND "nSectionid" = '5e000000-0000-4000-8000-000000000004' AND "nParentBundleid" IS NULL)
       AND (SELECT count(*) FROM public."BundleDetail" WHERE "nSectionid" = '5e000000-0000-4000-8000-000000000004' AND "cFilename" = 'D6.pdf') = 1$c$);
SELECT pg_temp.check_after('XF2-C4 Admin Copy into a stray sub-folder of the copied folder is still refused by the procedure',
  pg_temp.call('et_admin_copy_bundles', '5e000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000021', '["f0000000-0000-4000-8000-000000000004"]', 'c_c4'),
  $c$SELECT NOT EXISTS (SELECT 1 FROM public."BundleMaster" WHERE "cBundlename" = 'Shared F2' AND "nBundleid" <> 'f0000000-0000-4000-8000-000000000004')$c$);

SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, id, CASE WHEN ok THEN '' ELSE info END AS got FROM xf2_result ORDER BY id;
DO $t$ DECLARE n int; BEGIN
  SELECT count(*) INTO n FROM xf2_result WHERE NOT ok;
  IF n > 0 THEN RAISE EXCEPTION '% of % cases FAIL', n, (SELECT count(*) FROM xf2_result); END IF;
  RAISE NOTICE 'ALL % cases PASS', (SELECT count(*) FROM xf2_result);
END $t$;
ROLLBACK;
