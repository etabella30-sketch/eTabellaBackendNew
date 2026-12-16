-- =====================================================================================================================
-- TEST for dev_etabella_tech_uuid_2026-12-16_xsec_section_guard.sql (the folder / document section guard).
-- Scratch databases only (etabella_scratch_xsec*: the iso schema with production's folder triggers, trigger functions
-- and et_assign_bundles, built 2026-12-16). Everything it writes is rolled back, except XSG-R15, which commits on
-- purpose and must be refused (so nothing is stored). Prints one PASS / FAIL line per case and stops on any FAIL.
--
-- Case ids (for the permission regression suite and the integrity check):
--   XSG-R1..R14  changes the guard must refuse (SQLSTATE 23514 and the exact message)
--   XSG-R15      a refused change is refused at a real COMMIT and leaves no row
--   XSG-A1..A12  ordinary changes and the app's writers (Admin Move/Copy, Quick Assign, Evidence new folder, upload)
--                must still work
--   XSG-L1..L6   the cross-section rows left in place (owner D4/D6: test cases) block nothing until changed
--
-- Each case runs in a subtransaction: its change, then SET CONSTRAINTS ALL IMMEDIATE (fires the guard, which otherwise
-- waits for COMMIT), then its check, then it is undone.
-- =====================================================================================================================
\set ON_ERROR_STOP on
\pset pager off
DO $g$ BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_xsec%' THEN
    RAISE EXCEPTION 'Test database only (etabella_scratch_xsec*); refused on "%".', current_database();
  END IF;
END $g$;
SET search_path = sym, public;  -- as production's role

-- ---------------------------------------------------------------------------------------------------------------------
-- XSG-R15: a real COMMIT of a folder with a parent that does not exist is refused, and no row is stored.
-- (Only with the guard installed: without it the row would be stored, so the red run reports FAIL without committing.)
-- ---------------------------------------------------------------------------------------------------------------------
SELECT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_bundlemaster_section_guard') AS has_guard \gset
BEGIN;
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid")
VALUES ('f0000000-0000-4000-8000-0000000000f1', '5e000000-0000-4000-8000-000000000001', 'xsg-r15',
        'f0000000-0000-4000-8000-0000000000ff');
\if :has_guard
\set ON_ERROR_STOP off
COMMIT;
\set ON_ERROR_STOP on
\else
ROLLBACK;
\endif
DO $t$ BEGIN
  IF EXISTS (SELECT 1 FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-0000000000f1') THEN
    RAISE EXCEPTION 'FAIL XSG-R15: the folder with a missing parent was stored at COMMIT (row f0000000-...-0000000000f1 left in place)';
  ELSIF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_bundlemaster_section_guard') THEN
    RAISE NOTICE 'FAIL XSG-R15 real COMMIT refused: guard trigger trg_bundlemaster_section_guard is missing';
  ELSE
    RAISE NOTICE 'PASS XSG-R15 real COMMIT refused, no row stored';
  END IF;
END $t$;

BEGIN;
CREATE TEMP TABLE xsg_result (id text PRIMARY KEY, ok boolean NOT NULL, info text) ON COMMIT DROP;

-- A change that must be refused with exactly p_msg (SQLSTATE 23514).
CREATE FUNCTION pg_temp.refused(p_id text, p_op text, p_msg text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE v_state text; v_msg text;
BEGIN
  BEGIN
    SET CONSTRAINTS ALL DEFERRED;
    EXECUTE p_op;
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION USING ERRCODE = 'XS001', MESSAGE = 'not refused';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  INSERT INTO xsg_result VALUES (p_id, v_state = '23514' AND v_msg = p_msg, format('[%s] %s', v_state, v_msg));
END $f$;

-- A change that must go through, after which p_check must answer true. Undone afterwards.
CREATE FUNCTION pg_temp.allowed(p_id text, p_op text, p_check text) RETURNS void LANGUAGE plpgsql AS $f$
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
  INSERT INTO xsg_result VALUES (p_id, v_state = 'XS000', format('[%s] %s', v_state, v_msg));
END $f$;

-- Cross-section parent links among the test folders (the seed has exactly 2: the legacy L1 and L2).
CREATE FUNCTION pg_temp.links() RETURNS int LANGUAGE sql AS $f$
  SELECT count(*)::int FROM public."BundleMaster" c JOIN public."BundleMaster" p ON p."nBundleid" = c."nParentBundleid"
   WHERE c."nSectionid" <> p."nSectionid" AND c."nSectionid"::text LIKE '5e000000-%';
$f$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Seed (rolled back at the end). Case 0c..01; admin user 0a..01; sections:
--   S_MB 5e..01 Master Bundle (shared)   S_CB1 5e..02 Private Bundle of 0a..01   S_CB2 5e..03 Private Bundle of 0a..02
--   S_CO 5e..04 shared CO                S_CF 5e..05 Case Files of 0a..01
-- Folders: F1 f0..01 > F1a f0..02 > F1ai f0..03, F2 f0..04, F3 f0..05 (S_MB); P1 f0..11, P2 f0..12 "Folder 1" (S_CB1)
-- Legacy (written with triggers off, as found on production): L1 f0..21 (S_CB1) under F2; L2 f0..22 (S_CB2) under F3;
-- document D3 d0..03 (S_CF) in F2.
-- Documents: D1 d0..01 in F1a, D2 d0..02 in F2, D4 d0..04 at the top of S_MB.
-- ---------------------------------------------------------------------------------------------------------------------
INSERT INTO public."UserMaster" ("nUserid", "cEmail", "cStatus", "isAdmin")
VALUES ('0a000000-0000-4000-8000-000000000001', 'xsg-admin@example.invalid', 'A', true),
       ('0a000000-0000-4000-8000-000000000002', 'xsg-user@example.invalid', 'A', false);
INSERT INTO public."SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype", "nUserid") VALUES
  ('5e000000-0000-4000-8000-000000000001', '0c000000-0000-4000-8000-000000000001', 'XSG Master Bundle', 'MB', NULL),
  ('5e000000-0000-4000-8000-000000000002', '0c000000-0000-4000-8000-000000000001', 'XSG Private 1', 'CB', '0a000000-0000-4000-8000-000000000001'),
  ('5e000000-0000-4000-8000-000000000003', '0c000000-0000-4000-8000-000000000001', 'XSG Private 2', 'CB', '0a000000-0000-4000-8000-000000000002'),
  ('5e000000-0000-4000-8000-000000000004', '0c000000-0000-4000-8000-000000000001', 'XSG CO', 'CO', NULL),
  ('5e000000-0000-4000-8000-000000000005', '0c000000-0000-4000-8000-000000000001', 'XSG Case Files', 'CF', '0a000000-0000-4000-8000-000000000001');
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid") VALUES
  ('f0000000-0000-4000-8000-000000000001', '5e000000-0000-4000-8000-000000000001', 'Folder 1', NULL);
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid") VALUES
  ('f0000000-0000-4000-8000-000000000002', '5e000000-0000-4000-8000-000000000001', 'Folder 1a', 'f0000000-0000-4000-8000-000000000001');
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid") VALUES
  ('f0000000-0000-4000-8000-000000000003', '5e000000-0000-4000-8000-000000000001', 'Folder 1a-i', 'f0000000-0000-4000-8000-000000000002'),
  ('f0000000-0000-4000-8000-000000000004', '5e000000-0000-4000-8000-000000000001', 'Folder 2', NULL),
  ('f0000000-0000-4000-8000-000000000005', '5e000000-0000-4000-8000-000000000001', 'Folder 3', NULL),
  ('f0000000-0000-4000-8000-000000000011', '5e000000-0000-4000-8000-000000000002', 'Private 1', NULL),
  ('f0000000-0000-4000-8000-000000000012', '5e000000-0000-4000-8000-000000000002', 'Folder 1', NULL);
INSERT INTO public."BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cPath", "cStatus") VALUES
  ('d0000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000002', '5e000000-0000-4000-8000-000000000001', 'D1.pdf', 'doc/xsg/d1.pdf', 'C'),
  ('d0000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000004', '5e000000-0000-4000-8000-000000000001', 'D2.pdf', 'doc/xsg/d2.pdf', 'C'),
  ('d0000000-0000-4000-8000-000000000004', NULL, '5e000000-0000-4000-8000-000000000001', 'D4.pdf', 'doc/xsg/d4.pdf', 'C');
SET LOCAL session_replication_role = replica;  -- legacy rows: no triggers, as they were written before any guard
INSERT INTO public."BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid", "nHierarchyDepth") VALUES
  ('f0000000-0000-4000-8000-000000000021', '5e000000-0000-4000-8000-000000000002', 'Legacy 1', 'f0000000-0000-4000-8000-000000000004', 1),
  ('f0000000-0000-4000-8000-000000000022', '5e000000-0000-4000-8000-000000000003', 'Legacy 2', 'f0000000-0000-4000-8000-000000000005', 1);
INSERT INTO public."BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cPath", "cStatus") VALUES
  ('d0000000-0000-4000-8000-000000000003', 'f0000000-0000-4000-8000-000000000004', '5e000000-0000-4000-8000-000000000005', 'D3.pdf', 'doc/xsg/d3.pdf', 'C');
SET LOCAL session_replication_role = origin;
SET CONSTRAINTS ALL IMMEDIATE;  -- the seed itself must pass the guard
SET CONSTRAINTS ALL DEFERRED;
DO $t$ BEGIN
  IF pg_temp.links() <> 2 THEN RAISE EXCEPTION 'seed: expected 2 legacy links, found %', pg_temp.links(); END IF;
END $t$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Refused
-- ---------------------------------------------------------------------------------------------------------------------
SELECT pg_temp.refused('XSG-R1 folder moved under a folder of another section',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = 'f0000000-0000-4000-8000-000000000011' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$op$,
  'A folder can only be placed inside a folder of the same section.');
SELECT pg_temp.refused('XSG-R2 new folder under a folder of another section',
  $op$INSERT INTO public."BundleMaster" ("nSectionid", "cBundlename", "nParentBundleid") VALUES ('5e000000-0000-4000-8000-000000000001', 'xsg-r2', 'f0000000-0000-4000-8000-000000000011')$op$,
  'A folder can only be placed inside a folder of the same section.');
SELECT pg_temp.refused('XSG-R3 folder placed inside itself',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = "nBundleid" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$op$,
  'A folder cannot be placed inside itself or one of its own sub-folders.');
SELECT pg_temp.refused('XSG-R4 folder placed inside its own sub-folder (loop)',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = 'f0000000-0000-4000-8000-000000000003' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000001'$op$,
  'A folder cannot be placed inside itself or one of its own sub-folders.');
SELECT pg_temp.refused('XSG-R5 folder placed under a folder that does not exist',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = 'f0000000-0000-4000-8000-0000000000ff' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$op$,
  'The folder to place this folder in no longer exists.');
SELECT pg_temp.refused('XSG-R6 folder moved to another section without its sub-folders',
  $op$UPDATE public."BundleMaster" SET "nSectionid" = '5e000000-0000-4000-8000-000000000002', "nParentBundleid" = NULL WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000002'$op$,
  'A folder can only move to another section together with its sub-folders and documents.');
SELECT pg_temp.refused('XSG-R7 folder moved to another section without its documents',
  $op$UPDATE public."BundleMaster" SET "nSectionid" = '5e000000-0000-4000-8000-000000000002' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$op$,
  'A folder can only move to another section together with its sub-folders and documents.');
SELECT pg_temp.refused('XSG-R8 document moved into a folder of another section',
  $op$UPDATE public."BundleDetail" SET "nBundleid" = 'f0000000-0000-4000-8000-000000000011' WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000002'$op$,
  'A document can only be placed in a folder of the same section.');
SELECT pg_temp.refused('XSG-R9 document uploaded into a folder of another section (et_upload_updatefileinfo insert)',
  $op$INSERT INTO public."BundleDetail" ("nBundleid", "nSectionid", "cFilename", "cPath", "cStatus") VALUES ('f0000000-0000-4000-8000-000000000001', '5e000000-0000-4000-8000-000000000002', 'r9.pdf', 'doc/xsg/r9.pdf', 'C')$op$,
  'A document can only be placed in a folder of the same section.');
SELECT pg_temp.refused('XSG-R10 document placed in a folder that does not exist',
  $op$UPDATE public."BundleDetail" SET "nBundleid" = 'f0000000-0000-4000-8000-0000000000ff' WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000002'$op$,
  'The folder for this document no longer exists.');
SELECT pg_temp.refused('XSG-R11 Quick Assign of a folder whose name is already taken at the target (sub-folders would hang in the source section)',
  $op$SELECT public.et_assign_bundles('{"jFolders":"{f0000000-0000-4000-8000-000000000001}","jFiles":"{}","nSectionid":"5e000000-0000-4000-8000-000000000002","nBundleid":null,"nMasterid":"0a000000-0000-4000-8000-000000000001"}'::json, 'c_r11')$op$,
  'A folder can only be placed inside a folder of the same section.');
SELECT pg_temp.refused('XSG-R12 upload creates a folder under a folder of another section (et_upload_checkduplicacy)',
  $op$SELECT public.et_upload_checkduplicacy('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nSectionid":"5e000000-0000-4000-8000-000000000001","nBundleid":null,"d":[[1,0,"xsg-r12",true,null,"f0000000-0000-4000-8000-000000000011",null,null]]}'::json, 'c_r12')$op$,
  'A folder can only be placed inside a folder of the same section.');
SELECT pg_temp.refused('XSG-R13 Evidence new folder under a folder of another section (et_bundlebuilder)',
  $op$SELECT public.et_bundlebuilder('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nSectionid":"5e000000-0000-4000-8000-000000000001","nParentBundleid":"f0000000-0000-4000-8000-000000000011","cBundlename":"xsg-r13","permission":"N"}'::json, 'c_r13')$op$,
  'A folder can only be placed inside a folder of the same section.');
SELECT pg_temp.refused('XSG-R14 legacy folder moved under another folder of the wrong section',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = 'f0000000-0000-4000-8000-000000000001' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000021'$op$,
  'A folder can only be placed inside a folder of the same section.');

-- ---------------------------------------------------------------------------------------------------------------------
-- Allowed
-- ---------------------------------------------------------------------------------------------------------------------
SELECT pg_temp.allowed('XSG-A1 folder moved under another folder of its section',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = 'f0000000-0000-4000-8000-000000000001' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$op$,
  $c$SELECT "nParentBundleid" = 'f0000000-0000-4000-8000-000000000001' AND "nHierarchyDepth" = 1 FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$c$);
SELECT pg_temp.allowed('XSG-A2 sub-folder moved to the top level',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = NULL WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000002'$op$,
  $c$SELECT bool_and(CASE "nBundleid" WHEN 'f0000000-0000-4000-8000-000000000002' THEN "nParentBundleid" IS NULL AND "nHierarchyDepth" = 0 ELSE "nHierarchyDepth" = 1 END)
       FROM public."BundleMaster" WHERE "nBundleid" IN ('f0000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000003')$c$);
SELECT pg_temp.allowed('XSG-A3 Evidence new folder inside a folder (et_bundlebuilder)',
  $op$SELECT public.et_bundlebuilder('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nSectionid":"5e000000-0000-4000-8000-000000000001","nParentBundleid":"f0000000-0000-4000-8000-000000000001","cBundlename":"xsg-a3","permission":"N"}'::json, 'c_a3')$op$,
  $c$SELECT count(*) = 1 FROM public."BundleMaster" WHERE "cBundlename" = 'xsg-a3' AND "nParentBundleid" = 'f0000000-0000-4000-8000-000000000001' AND "nSectionid" = '5e000000-0000-4000-8000-000000000001'$c$);
SELECT pg_temp.allowed('XSG-A4 Evidence new folder at the top level (et_bundlebuilder)',
  $op$SELECT public.et_bundlebuilder('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nSectionid":"5e000000-0000-4000-8000-000000000002","nParentBundleid":null,"cBundlename":"xsg-a4","permission":"N"}'::json, 'c_a4')$op$,
  $c$SELECT count(*) = 1 FROM public."BundleMaster" WHERE "cBundlename" = 'xsg-a4' AND "nParentBundleid" IS NULL AND "nSectionid" = '5e000000-0000-4000-8000-000000000002'$c$);
SELECT pg_temp.allowed('XSG-A5 Admin Move of a 3-level folder with a document to the top of another section',
  $op$SELECT public.et_admin_move_bundles('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nToSectionid":"5e000000-0000-4000-8000-000000000004","nToBundleid":null,"jFolders":["f0000000-0000-4000-8000-000000000001"],"jFiles":[]}'::json, 'c_a5')$op$,
  $c$SELECT (SELECT count(*) FROM public."BundleMaster" WHERE "nBundleid" IN ('f0000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000003') AND "nSectionid" = '5e000000-0000-4000-8000-000000000004') = 3
       AND (SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000004' FROM public."BundleDetail" WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000001')
       AND pg_temp.links() = 2$c$);
SELECT pg_temp.allowed('XSG-A6 Admin Move of a folder into a folder of another section',
  $op$SELECT public.et_admin_move_bundles('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nToSectionid":"5e000000-0000-4000-8000-000000000002","nToBundleid":"f0000000-0000-4000-8000-000000000011","jFolders":["f0000000-0000-4000-8000-000000000003"],"jFiles":[]}'::json, 'c_a6')$op$,
  $c$SELECT "nParentBundleid" = 'f0000000-0000-4000-8000-000000000011' AND "nSectionid" = '5e000000-0000-4000-8000-000000000002' AND "nHierarchyDepth" = 1 AND pg_temp.links() = 2
       FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000003'$c$);
SELECT pg_temp.allowed('XSG-A7 Admin Copy of a 3-level folder with a document into another section',
  $op$SELECT public.et_admin_copy_bundles('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nToSectionid":"5e000000-0000-4000-8000-000000000004","nToBundleid":null,"jFolders":["f0000000-0000-4000-8000-000000000001"],"jFiles":[]}'::json, 'c_a7')$op$,
  $c$SELECT (SELECT count(*) FROM public."BundleMaster" WHERE "nSectionid" = '5e000000-0000-4000-8000-000000000004' AND "cBundlename" IN ('Folder 1', 'Folder 1a', 'Folder 1a-i')) = 3
       AND (SELECT count(*) FROM public."BundleDetail" WHERE "nSectionid" = '5e000000-0000-4000-8000-000000000004' AND "cFilename" = 'D1.pdf') = 1
       AND pg_temp.links() = 2$c$);
SELECT pg_temp.allowed('XSG-A8 Quick Assign of a 3-level folder into a private folder (first time)',
  $op$SELECT public.et_assign_bundles('{"jFolders":"{f0000000-0000-4000-8000-000000000001}","jFiles":"{}","nSectionid":"5e000000-0000-4000-8000-000000000002","nBundleid":"f0000000-0000-4000-8000-000000000011","nMasterid":"0a000000-0000-4000-8000-000000000001"}'::json, 'c_a8')$op$,
  $c$SELECT (SELECT count(*) FROM public."BundleMaster" WHERE "nSectionid" = '5e000000-0000-4000-8000-000000000002' AND "cBundlename" IN ('Folder 1a', 'Folder 1a-i')) = 2
       AND (SELECT count(*) FROM public."BDAssignment" WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000001' AND "nSectionid" = '5e000000-0000-4000-8000-000000000002') = 1
       AND pg_temp.links() = 2$c$);
SELECT pg_temp.allowed('XSG-A9 upload creates two folder levels inside a folder (et_upload_checkduplicacy)',
  $op$SELECT public.et_upload_checkduplicacy('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nSectionid":"5e000000-0000-4000-8000-000000000001","nBundleid":null,"d":[[1,0,"xsg-up",true,null,"f0000000-0000-4000-8000-000000000001",null,null],[2,1,"xsg-up-sub",true,null,null,null,null],[3,2,"a9.pdf",false,null,null,"10","pdf"]]}'::json, 'c_a9')$op$,
  $c$SELECT EXISTS (SELECT 1 FROM public."BundleMaster" s JOIN public."BundleMaster" t ON t."nBundleid" = s."nParentBundleid"
                     WHERE s."cBundlename" = 'xsg-up-sub' AND t."cBundlename" = 'xsg-up' AND t."nParentBundleid" = 'f0000000-0000-4000-8000-000000000001'
                       AND s."nSectionid" = '5e000000-0000-4000-8000-000000000001' AND t."nSectionid" = '5e000000-0000-4000-8000-000000000001')$c$);
SELECT pg_temp.allowed('XSG-A10 document uploaded into a folder of its section (et_upload_updatefileinfo insert)',
  $op$INSERT INTO public."BundleDetail" ("nBundleid", "nSectionid", "cFilename", "cPath", "cStatus") VALUES ('f0000000-0000-4000-8000-000000000001', '5e000000-0000-4000-8000-000000000001', 'a10.pdf', 'doc/xsg/a10.pdf', 'C')$op$,
  $c$SELECT count(*) = 1 FROM public."BundleDetail" WHERE "cFilename" = 'a10.pdf'$c$);
SELECT pg_temp.allowed('XSG-A11 document uploaded at the top of a section (no folder)',
  $op$INSERT INTO public."BundleDetail" ("nBundleid", "nSectionid", "cFilename", "cPath", "cStatus") VALUES (NULL, '5e000000-0000-4000-8000-000000000002', 'a11.pdf', 'doc/xsg/a11.pdf', 'C')$op$,
  $c$SELECT count(*) = 1 FROM public."BundleDetail" WHERE "cFilename" = 'a11.pdf'$c$);
SELECT pg_temp.allowed('XSG-A12 Admin Move of a document into a folder of another section',
  $op$SELECT public.et_admin_move_bundles('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nToSectionid":"5e000000-0000-4000-8000-000000000002","nToBundleid":"f0000000-0000-4000-8000-000000000011","jFolders":[],"jFiles":["d0000000-0000-4000-8000-000000000002"]}'::json, 'c_a12')$op$,
  $c$SELECT "nBundleid" = 'f0000000-0000-4000-8000-000000000011' AND "nSectionid" = '5e000000-0000-4000-8000-000000000002' FROM public."BundleDetail" WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000002'$c$);

-- ---------------------------------------------------------------------------------------------------------------------
-- Legacy rows (cross-section links left in place, owner D4/D6) block nothing until they are themselves changed
-- ---------------------------------------------------------------------------------------------------------------------
SELECT pg_temp.allowed('XSG-L1 legacy folder renamed',
  $op$UPDATE public."BundleMaster" SET "cBundlename" = 'Legacy 1 renamed' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000021'$op$,
  $c$SELECT "cBundlename" = 'Legacy 1 renamed' FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000021'$c$);
SELECT pg_temp.allowed('XSG-L2 folder holding a legacy sub-folder moved within its section',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = 'f0000000-0000-4000-8000-000000000001' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$op$,
  $c$SELECT "nParentBundleid" = 'f0000000-0000-4000-8000-000000000001' FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$c$);
SELECT pg_temp.allowed('XSG-L3 folder whose only sub-folder is a legacy one moved to another section',
  $op$UPDATE public."BundleMaster" SET "nSectionid" = '5e000000-0000-4000-8000-000000000004' WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000005'$op$,
  $c$SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000004' FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000005'$c$);
SELECT pg_temp.allowed('XSG-L4 legacy folder moved to the top of its own section',
  $op$UPDATE public."BundleMaster" SET "nParentBundleid" = NULL WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000021'$op$,
  $c$SELECT "nParentBundleid" IS NULL AND "nHierarchyDepth" = 0 AND pg_temp.links() = 1 FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000021'$c$);
SELECT pg_temp.allowed('XSG-L5 legacy document (Case Files document in a Master Bundle folder) renamed',
  $op$UPDATE public."BundleDetail" SET "cFilename" = 'D3 renamed.pdf' WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000003'$op$,
  $c$SELECT "cFilename" = 'D3 renamed.pdf' FROM public."BundleDetail" WHERE "nBundledetailid" = 'd0000000-0000-4000-8000-000000000003'$c$);
SELECT pg_temp.allowed('XSG-L6 Admin Move of a folder holding a legacy sub-folder and a legacy document to another section',
  $op$SELECT public.et_admin_move_bundles('{"nMasterid":"0a000000-0000-4000-8000-000000000001","nCaseid":"0c000000-0000-4000-8000-000000000001","nToSectionid":"5e000000-0000-4000-8000-000000000004","nToBundleid":null,"jFolders":["f0000000-0000-4000-8000-000000000004"],"jFiles":[]}'::json, 'c_l6')$op$,
  $c$SELECT "nSectionid" = '5e000000-0000-4000-8000-000000000004' FROM public."BundleMaster" WHERE "nBundleid" = 'f0000000-0000-4000-8000-000000000004'$c$);

-- ---------------------------------------------------------------------------------------------------------------------
-- Result
-- ---------------------------------------------------------------------------------------------------------------------
SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, id, CASE WHEN ok THEN '' ELSE info END AS got FROM xsg_result ORDER BY id;
DO $t$ DECLARE n int; BEGIN
  SELECT count(*) INTO n FROM xsg_result WHERE NOT ok;
  IF n > 0 THEN RAISE EXCEPTION '% of % cases FAIL', n, (SELECT count(*) FROM xsg_result); END IF;
  RAISE NOTICE 'ALL % cases PASS', (SELECT count(*) FROM xsg_result);
END $t$;
ROLLBACK;
