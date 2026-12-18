-- =====================================================================================================================
-- TEST of dev_etabella_tech_uuid_2026-12-17e_unzip_duplicates.sql (et_upload_unzip_extractation). ISOLATED TEST COPY
-- ONLY. Everything runs in ONE transaction that ends in ROLLBACK: no row is left behind. Each check raises an
-- exception on failure (psql -v ON_ERROR_STOP=1), so the first failing check stops the run.
--   T1 a file at the ZIP root uploaded to the section root gets a document (owner bug 1)
--   T2 a same-named document in the folder is never overwritten: a new document beside it, cDuplicate 'kept' (bug 2)
--   T3 cDuplicates 'skip': the same-named file gets no document, cDuplicate 'skipped', nothing written
--   T4 cDuplicates 'skip': a new name is saved as usual
--   T5 a folder at the ZIP root into the section root: folder created, file inside it
--   T6 1,000 files get 1,000 different storage paths (random 9-digit names collided)
--   T7 an unknown cDuplicates value acts as 'keep'
--   T8 a same-named document in the section root itself is not overwritten either
-- =====================================================================================================================
\set ON_ERROR_STOP on
BEGIN;

CREATE TEMP TABLE zt_ctx ON COMMIT DROP AS
SELECT s."nSectionid", s."nCaseid", (SELECT u."nUserid" FROM public."UserMaster" u ORDER BY u."nUserid" LIMIT 1) AS "nUserid"
  FROM public."SectionMaster" s
 WHERE coalesce(s."cFoldertype", '') <> 'TS'
 ORDER BY s."nSectionid" LIMIT 1;

CREATE TEMP TABLE zt_out (t text, "id" text, "name" text, "nBundledetailid" uuid, "cSavepath" text, "cDuplicate" text) ON COMMIT DROP;

-- Calls the procedure and keeps what its cursor returns.
CREATE FUNCTION pg_temp.zt_run(test text, bundle uuid, dup text, folders jsonb) RETURNS void LANGUAGE plpgsql AS $$
DECLARE c refcursor := 'zt_' || test; r record; ctx record;
BEGIN
  SELECT * INTO ctx FROM zt_ctx;
  PERFORM public.et_upload_unzip_extractation(json_build_object(
    'nUserid', ctx."nUserid", 'nBundleid', bundle, 'nSectionid', ctx."nSectionid", 'nCaseid', ctx."nCaseid",
    'nJobid', gen_random_uuid(), 'cDuplicates', dup, 'jFolders', folders::text), c);
  LOOP
    FETCH c INTO r;
    EXIT WHEN NOT FOUND;
    INSERT INTO zt_out VALUES (test, r."id", r."name", r."nBundledetailid", r."cSavepath",
      CASE WHEN to_jsonb(r) ? 'cDuplicate' THEN to_jsonb(r)->>'cDuplicate' END);
  END LOOP;
  CLOSE c;
END $$;

CREATE FUNCTION pg_temp.zt_file(id text, name text, parent text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('id', id, 'name', name, 'parentId', parent, 'isFolder', false, 'path', name) $$;

DO $$
DECLARE ctx record; f uuid; existing uuid; n int; o record;
BEGIN
  SELECT * INTO ctx FROM zt_ctx;

  -- T1
  PERFORM pg_temp.zt_run('t1', NULL, NULL, jsonb_build_array(pg_temp.zt_file('t1a', 'zt-root-file.pdf', NULL)));
  SELECT * INTO o FROM zt_out WHERE t = 't1';
  IF o."nBundledetailid" IS NULL THEN RAISE EXCEPTION 'T1 FAIL: root file in section root got no document'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public."BundleDetail" d WHERE d."nBundledetailid" = o."nBundledetailid"
                  AND d."nBundleid" IS NULL AND d."nSectionid" = ctx."nSectionid" AND d."cPath" = o."cSavepath") THEN
    RAISE EXCEPTION 'T1 FAIL: returned document is not the row in the section root'; END IF;
  IF o."cSavepath" !~ ('^doc/case' || ctx."nCaseid" || '/dc_[0-9a-f]{32}\.pdf$') THEN
    RAISE EXCEPTION 'T1 FAIL: storage path % has not the dc_<32 hex> form', o."cSavepath"; END IF;
  SELECT count(*) INTO n FROM public."BundleDetail" WHERE "cFilename" = 'zt-root-file.pdf' AND "nSectionid" = ctx."nSectionid";
  IF n <> 1 THEN RAISE EXCEPTION 'T1 FAIL: % rows for one file (unlinked rows left)', n; END IF;
  RAISE NOTICE 'T1 pass';

  -- T2
  INSERT INTO public."BundleMaster"("cBundlename", "nSectionid", "nCreateId", "dCreateDt")
  VALUES ('zt-F', ctx."nSectionid", ctx."nUserid", now()) RETURNING "nBundleid" INTO f;
  INSERT INTO public."BundleDetail"("nBundleid", "cFilename", "cPath", "nSectionid", "cStatus", "dCreateDt")
  VALUES (f, 'zt-same.pdf', 'doc/caseX/dc_EXISTING.pdf', ctx."nSectionid", 'C', now()) RETURNING "nBundledetailid" INTO existing;
  PERFORM pg_temp.zt_run('t2', f, NULL, jsonb_build_array(pg_temp.zt_file('t2a', 'zt-same.pdf', NULL)));
  SELECT * INTO o FROM zt_out WHERE t = 't2';
  IF o."nBundledetailid" IS NULL OR o."nBundledetailid" = existing THEN
    RAISE EXCEPTION 'T2 FAIL: entry mapped onto the existing document (overwrite)'; END IF;
  IF o."cSavepath" = 'doc/caseX/dc_EXISTING.pdf' THEN RAISE EXCEPTION 'T2 FAIL: entry would write over the existing file'; END IF;
  IF o."cDuplicate" IS DISTINCT FROM 'kept' THEN RAISE EXCEPTION 'T2 FAIL: cDuplicate is %, want kept', o."cDuplicate"; END IF;
  IF NOT EXISTS (SELECT 1 FROM public."BundleDetail" WHERE "nBundledetailid" = existing AND "cPath" = 'doc/caseX/dc_EXISTING.pdf' AND "cStatus" = 'C') THEN
    RAISE EXCEPTION 'T2 FAIL: existing document changed'; END IF;
  RAISE NOTICE 'T2 pass';

  -- T3 + T4 (same folder: zt-same.pdf now exists twice, zt-new.pdf does not)
  PERFORM pg_temp.zt_run('t3', f, 'skip', jsonb_build_array(pg_temp.zt_file('t3a', 'zt-same.pdf', NULL),
                                                            pg_temp.zt_file('t3b', 'zt-new.pdf', NULL)));
  SELECT * INTO o FROM zt_out WHERE t = 't3' AND "id" = 't3a';
  IF o."nBundledetailid" IS NOT NULL OR o."cSavepath" IS NOT NULL THEN RAISE EXCEPTION 'T3 FAIL: skipped file got a document or path'; END IF;
  IF o."cDuplicate" IS DISTINCT FROM 'skipped' THEN RAISE EXCEPTION 'T3 FAIL: cDuplicate is %, want skipped', o."cDuplicate"; END IF;
  SELECT count(*) INTO n FROM public."BundleDetail" WHERE "nBundleid" = f AND "cFilename" = 'zt-same.pdf';
  IF n <> 2 THEN RAISE EXCEPTION 'T3 FAIL: % same-named rows, want 2 (skip must add none)', n; END IF;
  RAISE NOTICE 'T3 pass';
  SELECT * INTO o FROM zt_out WHERE t = 't3' AND "id" = 't3b';
  IF o."nBundledetailid" IS NULL OR o."cDuplicate" IS NOT NULL THEN RAISE EXCEPTION 'T4 FAIL: new name under skip not saved as usual'; END IF;
  RAISE NOTICE 'T4 pass';

  -- T5
  PERFORM pg_temp.zt_run('t5', NULL, NULL, jsonb_build_array(
    jsonb_build_object('id', 't5d', 'name', 'zt-dir', 'parentId', NULL, 'isFolder', true, 'path', 'zt-dir/x.pdf'),
    pg_temp.zt_file('t5f', 'zt-in-dir.pdf', 't5d')));
  SELECT * INTO o FROM zt_out WHERE t = 't5';
  IF o."nBundledetailid" IS NULL OR NOT EXISTS (
       SELECT 1 FROM public."BundleDetail" d JOIN public."BundleMaster" b ON b."nBundleid" = d."nBundleid"
        WHERE d."nBundledetailid" = o."nBundledetailid" AND b."cBundlename" = 'zt-dir' AND b."nParentBundleid" IS NULL) THEN
    RAISE EXCEPTION 'T5 FAIL: file not inside the new root folder'; END IF;
  RAISE NOTICE 'T5 pass';

  -- T6
  PERFORM pg_temp.zt_run('t6', f, NULL, (SELECT jsonb_agg(pg_temp.zt_file('t6-' || i, 'zt-many-' || i || '.pdf', NULL))
                                            FROM generate_series(1, 1000) i));
  SELECT count(DISTINCT "cSavepath") INTO n FROM zt_out WHERE t = 't6' AND "cSavepath" IS NOT NULL;
  IF n <> 1000 THEN RAISE EXCEPTION 'T6 FAIL: % distinct paths for 1000 files', n; END IF;
  RAISE NOTICE 'T6 pass';

  -- T7
  PERFORM pg_temp.zt_run('t7', f, 'replace', jsonb_build_array(pg_temp.zt_file('t7a', 'zt-same.pdf', NULL)));
  SELECT * INTO o FROM zt_out WHERE t = 't7';
  IF o."nBundledetailid" IS NULL OR o."nBundledetailid" = existing OR o."cDuplicate" IS DISTINCT FROM 'kept' THEN
    RAISE EXCEPTION 'T7 FAIL: unknown value did not act as keep'; END IF;
  RAISE NOTICE 'T7 pass';

  -- T8
  INSERT INTO public."BundleDetail"("nBundleid", "cFilename", "cPath", "nSectionid", "cStatus", "dCreateDt")
  VALUES (NULL, 'zt-root-same.pdf', 'doc/caseX/dc_ROOTEXISTING.pdf', ctx."nSectionid", 'C', now()) RETURNING "nBundledetailid" INTO existing;
  PERFORM pg_temp.zt_run('t8', NULL, NULL, jsonb_build_array(pg_temp.zt_file('t8a', 'zt-root-same.pdf', NULL)));
  SELECT * INTO o FROM zt_out WHERE t = 't8';
  IF o."nBundledetailid" IS NULL OR o."nBundledetailid" = existing OR o."cSavepath" = 'doc/caseX/dc_ROOTEXISTING.pdf'
     OR o."cDuplicate" IS DISTINCT FROM 'kept' THEN
    RAISE EXCEPTION 'T8 FAIL: section-root same-named document not kept beside'; END IF;
  RAISE NOTICE 'T8 pass';

  RAISE NOTICE 'ALL 8 CHECKS PASS';
END $$;

ROLLBACK;
