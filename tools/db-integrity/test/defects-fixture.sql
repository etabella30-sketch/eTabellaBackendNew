-- =====================================================================================================================
-- Defect fixture for tools/db-integrity/folder-integrity-check.sql (2026-12-16). Loaded by folder-integrity-check.test.sh
-- into a NEW scratch database etabella_scratch_integrity* on the isolated stack (iso-postgres), nowhere else.
--
-- One case with exactly one of each defect the check must find. Rows go in with the folder triggers switched off for
-- this transaction (session_replication_role = replica), so loops, orphans and wrong stored counts can exist, and every
-- stored depth / count is written by hand:
--   parent loop                      PI Loop One <-> PI Loop Two                                   parent_loops 1
--   orphan folder                    PI Orphan (parent id that does not exist)                     orphan_folders 1
--   folder under another section     PI Private Under Shared (private section) under PI Alpha      folder_parent_in_other_section 1
--   document under another section   PIX-2 (private section) in folder PI Alpha (Master Bundle)    document_folder_in_other_section 1
--   document in a missing folder     PIX-3 (folder id that does not exist)                         document_folder_missing 1
--   folder below a hide, no own row  PI Alpha Two under hidden PI Alpha One (U hides Alpha, One)   unhidden_below_hidden 2
--                                    and PI Private Under Shared (U's own) under hidden PI Alpha
--   stored depth / counts wrong      PI Alpha Two depth 7 (is 2); PI Wrong Counts files 5 (are 0)  stored_counts_differ 2
-- =====================================================================================================================
\set ON_ERROR_STOP on
BEGIN;
DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_integrity%' THEN
    RAISE EXCEPTION 'Integrity-check test databases (etabella_scratch_integrity*) only; refused on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM public."BundleMaster") OR EXISTS (SELECT 1 FROM public."CaseMaster") THEN
    RAISE EXCEPTION 'This database is not empty; the defect fixture needs a new schema-only scratch database.';
  END IF;
END
$guard$;

SET LOCAL session_replication_role = replica;

INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno", "cClaimant", "cRespondent", "dCreateDt", "isArchived")
VALUES ('e2e10000-0000-4000-8000-000000000001', 'INTEGRITY test fixture', 'PI-0001', 'Claimant', 'Respondent', now(), false);
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname", "cFlag", "dCreateDt")
VALUES ('e2e10005-0000-4000-8000-000000000001', 'e2e10000-0000-4000-8000-000000000001', 'PI Team', 'C', now());
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "cStatus", "isAdmin", "dCreateDt")
VALUES ('e2e10001-0000-4000-8000-000000000001', 'PI', 'U', 'u@integrity-check.invalid', 'A', false, now());
INSERT INTO public."TeamRelation" ("nTRid", "nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus")
VALUES ('e2e10006-0000-4000-8000-000000000001', 'e2e10000-0000-4000-8000-000000000001', 'e2e10005-0000-4000-8000-000000000001',
        'e2e10001-0000-4000-8000-000000000001', 'acbac68b-0921-457d-8a6a-543197cfa312', 'A');
INSERT INTO public."SectionMaster" ("nSectionid", "nCaseid", "nUserid", "cFolder", "cFoldertype", "dCreateDt") VALUES
  ('e2e10002-0000-4000-8000-000000000001', 'e2e10000-0000-4000-8000-000000000001', NULL, 'Master Bundle', 'MB', now()),
  ('e2e10002-0000-4000-8000-000000000002', 'e2e10000-0000-4000-8000-000000000001', 'e2e10001-0000-4000-8000-000000000001',
   'Private Bundle', 'CB', now());

-- folders: id, parent, section, name, stored depth, stored files, stored files below (true values unless marked)
INSERT INTO public."BundleMaster" ("nBundleid", "nParentBundleid", "nSectionid", "cBundlename", "nHierarchyDepth", "nFileCount",
                                   "nFileCountDescendant", "dCreateDt", "nCreateId")
SELECT f::uuid, p::uuid, s::uuid, n, d, fc, fb, now(), 'e2e10001-0000-4000-8000-000000000001'
  FROM (VALUES
    -- PI Alpha: own file PIX-2 (filed from the private section) + PIX-1 below
    ('e2e10003-0000-4000-8000-000000000001', NULL,                                   'e2e10002-0000-4000-8000-000000000001', 'PI Alpha',                0, 1, 2),
    ('e2e10003-0000-4000-8000-000000000002', 'e2e10003-0000-4000-8000-000000000001', 'e2e10002-0000-4000-8000-000000000001', 'PI Alpha One',            1, 1, 1),
    ('e2e10003-0000-4000-8000-000000000003', 'e2e10003-0000-4000-8000-000000000002', 'e2e10002-0000-4000-8000-000000000001', 'PI Alpha Two',            7, 0, 0), -- depth is 2
    ('e2e10003-0000-4000-8000-000000000004', 'e2e10003-0000-4000-8000-000000000005', 'e2e10002-0000-4000-8000-000000000001', 'PI Loop One',             0, 0, 0),
    ('e2e10003-0000-4000-8000-000000000005', 'e2e10003-0000-4000-8000-000000000004', 'e2e10002-0000-4000-8000-000000000001', 'PI Loop Two',             0, 0, 0),
    ('e2e10003-0000-4000-8000-000000000006', 'e2e1dead-0000-4000-8000-000000000001', 'e2e10002-0000-4000-8000-000000000001', 'PI Orphan',               0, 0, 0),
    ('e2e10003-0000-4000-8000-000000000007', 'e2e10003-0000-4000-8000-000000000001', 'e2e10002-0000-4000-8000-000000000002', 'PI Private Under Shared', 1, 0, 0),
    ('e2e10003-0000-4000-8000-000000000008', NULL,                                   'e2e10002-0000-4000-8000-000000000001', 'PI Wrong Counts',         0, 5, 5)  -- are 0, 0
  ) v(f, p, s, n, d, fc, fb);

INSERT INTO public."BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cTab", "cPath", "cPage", "cFilesize",
                                   "cFiletype", "cStatus", "cIsindex", "dCreateDt", "nCreateId")
SELECT d::uuid, f::uuid, s::uuid, n, t, 'doc/integrity/' || t || '.pdf', '1', '1000', 'pdf', 'C', false, now(),
       'e2e10001-0000-4000-8000-000000000001'
  FROM (VALUES
    ('e2e10004-0000-4000-8000-000000000001', 'e2e10003-0000-4000-8000-000000000002', 'e2e10002-0000-4000-8000-000000000001', 'pi one.pdf',   'PIX-1'),
    ('e2e10004-0000-4000-8000-000000000002', 'e2e10003-0000-4000-8000-000000000001', 'e2e10002-0000-4000-8000-000000000002', 'pi two.pdf',   'PIX-2'),
    ('e2e10004-0000-4000-8000-000000000003', 'e2e1dead-0000-4000-8000-000000000002', 'e2e10002-0000-4000-8000-000000000001', 'pi three.pdf', 'PIX-3')
  ) v(d, f, s, n, t);

-- U hides PI Alpha and PI Alpha One; PI Alpha Two was "made later" and has no row
INSERT INTO public."BMPermission" ("nUserid", "nBundleid", "nTRid") VALUES
  ('e2e10001-0000-4000-8000-000000000001', 'e2e10003-0000-4000-8000-000000000001', 'e2e10006-0000-4000-8000-000000000001'),
  ('e2e10001-0000-4000-8000-000000000001', 'e2e10003-0000-4000-8000-000000000002', 'e2e10006-0000-4000-8000-000000000001');

COMMIT;
SELECT 'INTEGRITY DEFECT FIXTURE LOADED';
