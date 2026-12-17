-- =====================================================================================================================
-- DRAFT 2026-12-17. NOT APPLIED anywhere. Needs the owner's yes before it is applied on the isolated test copy, and
-- again before production (etabella_tech_uuid). Requires 2026-12-17a (audit log, helpers) and 2026-12-17b (stored
-- files: proof that a document came from the batch).
-- Plan: qa-reports/upload-redesign-2026-12-17/PLAN.md section 7 (all), 9 G6, decisions D10-D16.
-- Plain-English guide: docs/upload-redesign-2026-12-17/DB-DRAFTS.md (change 3).
--
-- Load file storage (G6). The Excel / CSV itself goes to the bucket like a document (NOT stored as a document, and no
-- file bytes in the database); the database keeps:
--   "UploadLoadFile"       one row per load file given to a batch: name, type, where it came from (own slot, found in
--                          the folder, found in the ZIP, found by the server), bucket key + version, size, SHA-256,
--                          declared row count, the header mapping, the common path start removed (7.3), status,
--                          uploader, who confirmed the import and when. Choosing a corrected file again adds version 2,
--                          3 ...; the earlier one is marked 'superseded' (never deleted).
--   "UploadLoadFileRow"    one row per spreadsheet row: row number, the raw values as read (JSON), folder row or not,
--                          the match result (exact / suggested / ambiguous / unmatched / conflict, 7.3), the decision
--                          (auto / pending / confirmed / chosen / rejected), the matched upload file (+ path inside the
--                          ZIP) or folder, the candidates offered, who decided and when.
--   "UploadLoadFileApply"  one row per document (or folder) the details were written to: result (applied / unchanged /
--                          refused / skipped / failed), message, Batch file log id (old -> new values live in
--                          "BatchlogDetail" and in "UploadAudit"), time. A row matched to an original and its PDF
--                          (D13) gets two. APPEND-ONLY.
-- Guards (triggers): no row of the three tables can be deleted or truncated; the raw values, row numbers, file
--   identity (name, key, version, size, checksum, owner, case, batch) can never be changed once written.
--
-- NEW procedures (parameter json, ref refcursor). Writers are called by the upload app on the uploader's behalf;
-- every one re-checks: active member of the case, the uploader is the person who started the batch, every upload
-- file / folder / document named belongs to THIS batch (7.6), the load file's status allows the step.
--   et_upload_loadfile_add       new load file (version) for a batch                       -> audit 'loadfile_added'
--   et_upload_loadfile_rows_add  raw rows, in chunks of up to 5,000; repeating a chunk is harmless; a row number
--                                already stored with OTHER values is refused
--   et_upload_loadfile_match     the server's match results (chunks); bLast sets 'checked' or 'review'
--   et_upload_loadfile_decide    the person's review: confirm a suggestion, choose among the candidates, reject;
--                                bConfirm = "Start upload" / "Confirm import": anything not reviewed is not applied
--                                                                                          -> audit 'match_*', 'import_confirmed'
--   et_upload_loadfile_applied   the result of writing a row's details to a document / folder, only after the import
--                                was confirmed (every import has one 'import_confirmed' with who) -> audit 'details_applied'
--   et_upload_loadfile_get       header + counts (cView as Processes; 'own' = the uploader) -> also gives the bucket key
--                                for "Download load file", so only people who can see the run can download it (G6)
--   et_upload_loadfile_rows      the rows, paged, with their latest result (validation screen, report)
-- These procedures do NOT write document details themselves: that stays with the Batch file path
-- (et_admin_update_bundle_details or its successor), which logs old -> new (G4, 7.6).
-- No foreign key to UploadMaster / UploadDetail / BundleDetail (existing deletes, see 2026-12-17a).
-- Nothing in this script changes or deletes an existing row. No existing table or procedure is changed.
-- Re-runnable. Refuses any database but etabella_tech_uuid and the test ones.
-- ROLLBACK: ..._rollback.sql (drops the procedures; the tables and their rows are KEPT).
-- CHECK (read-only): ..._check_readonly.sql.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

DO $pre$
BEGIN
  IF to_regclass('public."UploadAudit"') IS NULL OR to_regclass('public."UploadStoredFile"') IS NULL
     OR (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%upload17%'
           AND p.proname IN ('fn_upload_append_only', 'et_upload17_jsonb', 'et_upload17_member', 'et_upload17_doc_case')) <> 4 THEN
    RAISE EXCEPTION 'Apply 2026-12-17a (audit log) and 2026-12-17b (stored files) first.';
  END IF;
  IF (to_regclass('public."UploadLoadFile"') IS NOT NULL
        AND obj_description(to_regclass('public."UploadLoadFile"'), 'pg_class') IS DISTINCT FROM 'upload17c: load file of an upload batch (G6)')
     OR (to_regclass('public."UploadLoadFileRow"') IS NOT NULL
        AND obj_description(to_regclass('public."UploadLoadFileRow"'), 'pg_class') IS DISTINCT FROM 'upload17c: rows of a load file')
     OR (to_regclass('public."UploadLoadFileApply"') IS NOT NULL
        AND obj_description(to_regclass('public."UploadLoadFileApply"'), 'pg_class') IS DISTINCT FROM 'upload17c: details written from a load file, append-only') THEN
    RAISE EXCEPTION 'A load-file table exists and is not this migration''s. Stop and compare first.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
               AND p.proname IN ('fn_upload_keep_columns', 'et_upload17_doc_in_batch', 'et_upload_loadfile_add',
                                 'et_upload_loadfile_rows_add', 'et_upload_loadfile_match', 'et_upload_loadfile_decide',
                                 'et_upload_loadfile_applied', 'et_upload_loadfile_get', 'et_upload_loadfile_rows')
               AND p.prosrc NOT LIKE '%upload17%') THEN
    RAISE EXCEPTION 'A procedure with one of this script''s names exists and is not this migration''s. Stop and compare first.';
  END IF;
END
$pre$;

BEGIN;

-- ---------------------------------------------------------------------------------------------------------------------
-- Tables
CREATE TABLE IF NOT EXISTS public."UploadLoadFile" (
  "nLoadfileid"    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid"        uuid NOT NULL,
  "nSectionid"     uuid,                                    -- the batch's section (UploadMaster."nSectionid")
  "nUPid"          uuid NOT NULL,                           -- the batch
  "nVersion"       integer NOT NULL CHECK ("nVersion" >= 1),
  "cName"          varchar(260) NOT NULL,                   -- file name as the user had it
  "cType"          varchar(4) NOT NULL CHECK ("cType" IN ('xlsx', 'csv')),
  "cSource"        varchar(6) NOT NULL CHECK ("cSource" IN ('chosen', 'folder', 'zip', 'server')),
  "cInnerPath"     varchar(2000),                           -- its place inside the folder / ZIP when found there
  "cPath"          varchar(500) NOT NULL,                   -- bucket key (doc/case<nCaseid>/...)
  "cVersion"       varchar(200),                            -- bucket version id, when given
  "nBytes"         bigint NOT NULL CHECK ("nBytes" >= 0),
  "cSha256"        char(64) NOT NULL CHECK ("cSha256" ~ '^[0-9a-f]{64}$'),
  "nRows"          integer NOT NULL CHECK ("nRows" >= 0),   -- data rows declared by the reader
  "jColumns"       jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof("jColumns") = 'object'),
  "cPathPrefix"    varchar(2000),                           -- the common start removed from every Excel path (7.3)
  "cStatus"        varchar(10) NOT NULL DEFAULT 'received'
                   CHECK ("cStatus" IN ('received', 'checked', 'review', 'confirmed', 'applying', 'done',
                                        'superseded', 'cancelled', 'expired')),
  "nOwnerid"       uuid NOT NULL,                           -- the uploader (UploadMaster."nUserid")
  "nConfirmUserid" uuid,
  "dConfirmDt"     timestamptz,
  "dCreateDt"      timestamptz NOT NULL DEFAULT clock_timestamp(),
  "dUpdateDt"      timestamptz NOT NULL DEFAULT clock_timestamp(),
  "dEndDt"         timestamptz,
  CONSTRAINT "UploadLoadFile_batch_version" UNIQUE ("nUPid", "nVersion")
);
COMMENT ON TABLE public."UploadLoadFile" IS 'upload17c: load file of an upload batch (G6)';
CREATE INDEX IF NOT EXISTS "UploadLoadFile_case" ON public."UploadLoadFile" ("nCaseid", "dCreateDt" DESC);

CREATE TABLE IF NOT EXISTS public."UploadLoadFileRow" (
  "nLoadfileid"     uuid NOT NULL REFERENCES public."UploadLoadFile" ("nLoadfileid"),
  "nRowno"          integer NOT NULL CHECK ("nRowno" >= 1),     -- the spreadsheet row number the user sees
  "jValues"         jsonb NOT NULL CHECK (jsonb_typeof("jValues") = 'object'),   -- raw values, keyed by the header
  "bFolder"         boolean NOT NULL DEFAULT false,             -- the path ends at a folder (sets its reference)
  "cPathKey"        varchar(2000),                              -- the path as compared (matching engine's form)
  "cMatch"          varchar(10) CHECK ("cMatch" IN ('exact', 'suggested', 'ambiguous', 'unmatched', 'conflict')),
  "cDecision"       varchar(10) CHECK ("cDecision" IN ('auto', 'pending', 'confirmed', 'chosen', 'rejected')),
  "nUDid"           uuid,                                       -- matched upload file (for a ZIP entry: the ZIP's row)
  "cEntryPath"      varchar(2000),                              -- matched path inside that ZIP
  "nBundleid"       uuid,                                       -- matched folder (folder rows)
  "jCandidates"     jsonb CHECK ("jCandidates" IS NULL OR jsonb_typeof("jCandidates") = 'array'),
  "nDecisionUserid" uuid,
  "dDecisionDt"     timestamptz,
  "dCreateDt"       timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY ("nLoadfileid", "nRowno")
);
COMMENT ON TABLE public."UploadLoadFileRow" IS 'upload17c: rows of a load file';
CREATE INDEX IF NOT EXISTS "UploadLoadFileRow_match" ON public."UploadLoadFileRow" ("nLoadfileid", "cMatch", "cDecision");
CREATE INDEX IF NOT EXISTS "UploadLoadFileRow_file"  ON public."UploadLoadFileRow" ("nLoadfileid", "nUDid") WHERE "nUDid" IS NOT NULL;

CREATE TABLE IF NOT EXISTS public."UploadLoadFileApply" (
  "nApplyid"        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  "nLoadfileid"     uuid NOT NULL,
  "nRowno"          integer NOT NULL,
  "nBundledetailid" uuid,                                       -- the document filled
  "nBundleid"       uuid,                                       -- or the folder (folder rows)
  "cResult"         varchar(10) NOT NULL CHECK ("cResult" IN ('applied', 'unchanged', 'refused', 'skipped', 'failed')),
  "cMessage"        varchar(1000),
  "nBlogid"         uuid,                                       -- the Batch file log ("Batchlog") of the write
  "nUserid"         uuid,                                       -- on whose behalf (the uploader)
  "dAppliedDt"      timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "UploadLoadFileApply_row" FOREIGN KEY ("nLoadfileid", "nRowno")
    REFERENCES public."UploadLoadFileRow" ("nLoadfileid", "nRowno"),
  CONSTRAINT "UploadLoadFileApply_one_target" CHECK (("nBundledetailid" IS NULL) <> ("nBundleid" IS NULL))
);
COMMENT ON TABLE public."UploadLoadFileApply" IS 'upload17c: details written from a load file, append-only';
CREATE INDEX IF NOT EXISTS "UploadLoadFileApply_row"      ON public."UploadLoadFileApply" ("nLoadfileid", "nRowno", "nApplyid");
CREATE INDEX IF NOT EXISTS "UploadLoadFileApply_document" ON public."UploadLoadFileApply" ("nBundledetailid") WHERE "nBundledetailid" IS NOT NULL;

-- ---------------------------------------------------------------------------------------------------------------------
-- Guards
CREATE OR REPLACE FUNCTION public.fn_upload_keep_columns()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
  c text; o jsonb; n jsonb;
BEGIN
  -- upload17: keep-columns guard (2026-12-17c). A DELETE is refused; an UPDATE may not change the columns named in
  -- the trigger's arguments.
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION USING ERRCODE = 'insufficient_privilege',
      MESSAGE = format('Rows of %s cannot be deleted.', TG_TABLE_NAME);
  END IF;
  IF TG_NARGS > 0 THEN
    o := to_jsonb(OLD);
    n := to_jsonb(NEW);
    FOREACH c IN ARRAY TG_ARGV LOOP
      IF (o -> c) IS DISTINCT FROM (n -> c) THEN
        RAISE EXCEPTION USING ERRCODE = 'insufficient_privilege',
          MESSAGE = format('%s.%s cannot be changed once written.', TG_TABLE_NAME, c);
      END IF;
    END LOOP;
  END IF;
  RETURN NEW;
END
$function$;

DO $t$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFile"'::regclass AND tgname = 'trg_uploadloadfile_keep') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfile_keep BEFORE UPDATE OR DELETE ON public."UploadLoadFile"
      FOR EACH ROW EXECUTE FUNCTION public.fn_upload_keep_columns('nLoadfileid', 'nCaseid', 'nSectionid', 'nUPid',
        'nVersion', 'cName', 'cType', 'cSource', 'cInnerPath', 'cPath', 'cVersion', 'nBytes', 'cSha256', 'nRows',
        'jColumns', 'cPathPrefix', 'nOwnerid', 'dCreateDt')$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFile"'::regclass AND tgname = 'trg_uploadloadfile_no_truncate') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfile_no_truncate BEFORE TRUNCATE ON public."UploadLoadFile"
      FOR EACH STATEMENT EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFileRow"'::regclass AND tgname = 'trg_uploadloadfilerow_keep') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfilerow_keep BEFORE UPDATE OR DELETE ON public."UploadLoadFileRow"
      FOR EACH ROW EXECUTE FUNCTION public.fn_upload_keep_columns('nLoadfileid', 'nRowno', 'jValues', 'bFolder', 'dCreateDt')$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFileRow"'::regclass AND tgname = 'trg_uploadloadfilerow_no_truncate') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfilerow_no_truncate BEFORE TRUNCATE ON public."UploadLoadFileRow"
      FOR EACH STATEMENT EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFileApply"'::regclass AND tgname = 'trg_uploadloadfileapply_no_change') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfileapply_no_change BEFORE UPDATE OR DELETE ON public."UploadLoadFileApply"
      FOR EACH ROW EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFileApply"'::regclass AND tgname = 'trg_uploadloadfileapply_no_truncate') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfileapply_no_truncate BEFORE TRUNCATE ON public."UploadLoadFileApply"
      FOR EACH STATEMENT EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
END
$t$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Helper: the document came from this batch (its upload file row, or a stored file of the batch: ZIP entries,
-- converted PDFs, replacements). 7.6 "rows reach only documents of this upload".
CREATE OR REPLACE FUNCTION public.et_upload17_doc_in_batch(p_doc uuid, p_batch uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  -- upload17: document of this batch (2026-12-17c)
  SELECT p_doc IS NOT NULL AND p_batch IS NOT NULL AND (
         EXISTS (SELECT 1 FROM "UploadDetail" ud WHERE ud."nUPid" = p_batch AND ud."nBundledetailid" = p_doc)
      OR EXISTS (SELECT 1 FROM "UploadStoredFile" s WHERE s."nUPid" = p_batch AND s."nBundledetailid" = p_doc))
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_add
-- parameter: nMasterid (the uploader), nCaseid, nUPid, cName, cType ('xlsx' | 'csv'),
--   cSource ('chosen' own slot | 'folder' found in the chosen folder | 'zip' found in the ZIP by the page |
--            'server' found by the server in the ZIP), cInnerPath (required unless 'chosen'),
--   cPath (bucket key, must start doc/case<nCaseid>/), cVersion, nBytes, cSha256, nRows, jColumns, cPathPrefix.
-- Answer: msg 1, nLoadfileid, nVersion  |  msg -1, value.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_add(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: load file add (2026-12-17c)
  maxBytes constant bigint := 209715200;   -- 200 MB
  maxRows  constant int := 1000000;
  vUser uuid; vCase uuid; vBatch uuid; vName text; vType text; vSource text; vInner text; vPath text; vVer text;
  vBytes bigint; vSha text; vRows int; jCols jsonb; vPrefix text;
  vBatchCase uuid; vOwner uuid; vSection uuid; vVersion int; vId uuid; cRefusal text;
BEGIN
  BEGIN
    vUser   := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vBatch  := NULLIF(parameter ->> 'nUPid', '')::uuid;
    vName   := NULLIF(btrim(parameter ->> 'cName'), '');
    vType   := lower(NULLIF(btrim(parameter ->> 'cType'), ''));
    vSource := NULLIF(btrim(parameter ->> 'cSource'), '');
    vInner  := NULLIF(btrim(parameter ->> 'cInnerPath'), '');
    vPath   := NULLIF(btrim(parameter ->> 'cPath'), '');
    vVer    := NULLIF(btrim(parameter ->> 'cVersion'), '');
    vBytes  := NULLIF(parameter ->> 'nBytes', '')::bigint;
    vSha    := lower(NULLIF(btrim(parameter ->> 'cSha256'), ''));
    vRows   := NULLIF(parameter ->> 'nRows', '')::int;
    jCols   := COALESCE(et_upload17_jsonb(parameter -> 'jColumns'), '{}'::jsonb);
    vPrefix := NULLIF(parameter ->> 'cPathPrefix', '');
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vUser IS NULL OR vCase IS NULL OR vBatch IS NULL) THEN
    cRefusal := 'The case, the upload or the user is missing.';
  END IF;
  IF cRefusal IS NULL AND NOT et_upload17_member(vUser, vCase) THEN
    cRefusal := 'Case access required.';
  END IF;
  IF cRefusal IS NULL THEN
    SELECT um."nCaseid", um."nUserid", um."nSectionid" INTO vBatchCase, vOwner, vSection
      FROM "UploadMaster" um WHERE um."nUPid" = vBatch;
    IF vBatchCase IS DISTINCT FROM vCase THEN
      cRefusal := 'This upload is not in this case.';
    ELSIF vOwner IS DISTINCT FROM vUser THEN
      cRefusal := 'Only the person who started this upload can give it a load file.';
    END IF;
  END IF;
  IF cRefusal IS NULL THEN
    cRefusal := CASE
      WHEN vName IS NULL OR length(vName) > 260 OR vName ~ '[/\\]' THEN 'The load file name is missing, too long or not valid.'
      WHEN vType IS NULL OR vType NOT IN ('xlsx', 'csv') THEN 'A load file must be .xlsx or .csv.'
      WHEN lower(vName) NOT LIKE ('%.' || vType) THEN 'The load file name does not end in .' || vType || '.'
      WHEN vSource IS NULL OR vSource NOT IN ('chosen', 'folder', 'zip', 'server') THEN 'The request is not valid.'
      WHEN vSource <> 'chosen' AND vInner IS NULL THEN 'The place of the load file inside the folder or ZIP is missing.'
      WHEN length(vInner) > 2000 THEN 'The place of the load file inside the folder or ZIP is too long.'
      WHEN vPath IS NULL OR length(vPath) > 500 OR vPath NOT LIKE ('doc/case' || vCase::text || '/%')
           OR vPath LIKE '%..%' OR position(E'\\' IN vPath) > 0 THEN 'The storage path of the load file is not valid.'
      WHEN length(vVer) > 200 THEN 'The storage version is too long.'
      WHEN vBytes IS NULL OR vBytes < 0 OR vBytes > maxBytes THEN 'The load file size is missing or too large.'
      WHEN vSha IS NULL OR vSha !~ '^[0-9a-f]{64}$' THEN 'The SHA-256 must be 64 hexadecimal characters.'
      WHEN vRows IS NULL OR vRows < 0 OR vRows > maxRows THEN format('A load file can have at most %s rows.', maxRows)
      WHEN jsonb_typeof(jCols) <> 'object' OR length(jCols::text) > 32000 THEN 'The column list is not valid.'
      WHEN length(vPrefix) > 2000 THEN 'The common path start is too long.'
    END;
  END IF;
  IF cRefusal IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('upload17-lf-batch:' || vBatch::text));
    IF EXISTS (SELECT 1 FROM "UploadLoadFile" l WHERE l."nUPid" = vBatch AND l."cStatus" IN ('cancelled', 'expired')) THEN
      cRefusal := 'This upload was cancelled or has expired.';
    ELSIF EXISTS (SELECT 1 FROM "UploadLoadFile" l WHERE l."nUPid" = vBatch AND l."cStatus" IN ('confirmed', 'applying', 'done')) THEN
      cRefusal := 'Details from a load file are already used for this upload; another load file cannot be added.';
    END IF;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  SELECT COALESCE(max(l."nVersion"), 0) + 1 INTO vVersion FROM "UploadLoadFile" l WHERE l."nUPid" = vBatch;
  UPDATE "UploadLoadFile" SET "cStatus" = 'superseded', "dUpdateDt" = clock_timestamp(), "dEndDt" = clock_timestamp()
   WHERE "nUPid" = vBatch AND "cStatus" IN ('received', 'checked', 'review');
  INSERT INTO "UploadLoadFile" ("nCaseid", "nSectionid", "nUPid", "nVersion", "cName", "cType", "cSource", "cInnerPath",
                                "cPath", "cVersion", "nBytes", "cSha256", "nRows", "jColumns", "cPathPrefix", "nOwnerid")
  VALUES (vCase, vSection, vBatch, vVersion, vName, vType, vSource, vInner,
          vPath, vVer, vBytes, vSha, vRows, jCols, vPrefix, vOwner)
  RETURNING "nLoadfileid" INTO vId;
  INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
  VALUES (vCase, vBatch, vUser, vOwner, CASE WHEN vSource = 'server' THEN 'upload-app' ELSE 'upload-page' END, 'loadfile_added',
          jsonb_build_object('nLoadfileid', vId, 'nVersion', vVersion, 'cName', vName, 'cSource', vSource,
                             'cInnerPath', vInner, 'nRows', vRows, 'nBytes', vBytes, 'cSha256', vSha));
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vId AS "nLoadfileid", vVersion AS "nVersion";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_rows_add
-- parameter: nMasterid (the uploader), nLoadfileid, jRows: [{nRowno, jValues, bFolder?, cPathKey?}, ...] (1 to 5,000)
-- Answer: msg 1, nAdded, nReceived (rows stored so far), bComplete (= all declared rows are in)  |  msg -1, value.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_rows_add(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: load file rows add (2026-12-17c)
  maxPerCall constant int := 5000;
  vUser uuid; vId uuid; jRows jsonb; lf record; nAdded int := 0; nHave int; cRefusal text;
BEGIN
  BEGIN
    vUser := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId   := NULLIF(parameter ->> 'nLoadfileid', '')::uuid;
    jRows := et_upload17_jsonb(parameter -> 'jRows');
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vUser IS NULL OR vId IS NULL OR jRows IS NULL OR jsonb_typeof(jRows) <> 'array') THEN
    cRefusal := 'The request is not valid.';
  END IF;
  IF cRefusal IS NULL AND (jsonb_array_length(jRows) < 1 OR jsonb_array_length(jRows) > maxPerCall) THEN
    cRefusal := format('Send between 1 and %s rows at a time.', maxPerCall);
  END IF;
  IF cRefusal IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('upload17-lf:' || vId::text));
    SELECT l."nCaseid", l."nOwnerid", l."cStatus", l."nRows" INTO lf FROM "UploadLoadFile" l WHERE l."nLoadfileid" = vId;
    IF NOT FOUND THEN
      cRefusal := 'Load file not found.';
    ELSIF lf."nOwnerid" IS DISTINCT FROM vUser THEN
      cRefusal := 'Only the person who started this upload can add rows to its load file.';
    ELSIF NOT et_upload17_member(vUser, lf."nCaseid") THEN
      cRefusal := 'Case access required.';
    ELSIF lf."cStatus" <> 'received' THEN
      cRefusal := 'Rows can only be added before the load file is checked.';
    END IF;
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _ulr17 (o int, rowno int, vals jsonb, folder boolean, pkey text) ON COMMIT DROP;
  TRUNCATE _ulr17;  -- this session's own temp table of this call, never a real table
  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _ulr17
      SELECT x.o::int, (x.e ->> 'nRowno')::int,
             CASE WHEN jsonb_typeof(x.e -> 'jValues') = 'string' THEN (x.e ->> 'jValues')::jsonb ELSE x.e -> 'jValues' END,
             COALESCE((x.e ->> 'bFolder')::boolean, false),
             NULLIF(x.e ->> 'cPathKey', '')
        FROM jsonb_array_elements(jRows) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'A row of the list is not valid.';
    END;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT format('Item %s: %s', t.o, t.why) INTO cRefusal FROM (
      SELECT r.o, 1 AS k, 'the row number is missing or not valid.' AS why FROM _ulr17 r
       WHERE r.rowno IS NULL OR r.rowno < 1 OR r.rowno > 1000001
      UNION ALL
      SELECT r.o, 2, 'the values must be a JSON object.' FROM _ulr17 r
       WHERE r.vals IS NULL OR jsonb_typeof(r.vals) <> 'object'
      UNION ALL
      SELECT r.o, 3, 'the values are too long.' FROM _ulr17 r WHERE length(r.vals::text) > 32000
      UNION ALL
      SELECT r.o, 4, 'the compared path is too long.' FROM _ulr17 r WHERE length(r.pkey) > 2000
      UNION ALL
      SELECT r.o, 5, 'the same row number is listed twice.' FROM _ulr17 r
       WHERE EXISTS (SELECT 1 FROM _ulr17 q WHERE q.rowno = r.rowno AND q.o <> r.o)
      UNION ALL
      SELECT r.o, 6, format('row %s was already received with other values.', r.rowno) FROM _ulr17 r
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = r.rowno
       WHERE s."jValues" <> r.vals OR s."bFolder" <> r.folder
    ) t ORDER BY t.o, t.k LIMIT 1;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT count(*) INTO nHave FROM (
      SELECT s."nRowno" FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId
      UNION
      SELECT r.rowno FROM _ulr17 r) u;
    IF nHave > lf."nRows" THEN
      cRefusal := format('The load file declared %s rows; these rows would make %s.', lf."nRows", nHave);
    END IF;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  INSERT INTO "UploadLoadFileRow" ("nLoadfileid", "nRowno", "jValues", "bFolder", "cPathKey")
  SELECT vId, r.rowno, r.vals, r.folder, r.pkey FROM _ulr17 r ORDER BY r.rowno
  ON CONFLICT ("nLoadfileid", "nRowno") DO NOTHING;
  GET DIAGNOSTICS nAdded = ROW_COUNT;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, nAdded AS "nAdded", nHave AS "nReceived", (nHave = lf."nRows") AS "bComplete";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_match
-- parameter: nMasterid (the uploader, on whose behalf the server matches), nLoadfileid, bLast (true on the last chunk),
--   jRows: [{nRowno, cMatch, nUDid?, cEntryPath?, nBundleid?, jCandidates?}, ...] (0 to 5,000; 0 allowed with bLast)
--   cMatch 'exact' / 'suggested': a target (nUDid [+ cEntryPath inside that ZIP], or nBundleid for a folder row);
--   'ambiguous': no target, jCandidates = [{nUDid, cEntryPath?, nBundleid?, cName?}, ...] (2 or more);
--   'unmatched' / 'conflict': no target, no candidates.
-- Matching a row again clears an earlier decision on it (the person reviews it again).
-- Answer: msg 1, cStatus, counts  |  msg -1, value.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_match(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: load file match (2026-12-17c)
  maxPerCall constant int := 5000;
  vUser uuid; vId uuid; jRows jsonb; bLast boolean; lf record; nHave int; vStatus text; cRefusal text;
BEGIN
  BEGIN
    vUser := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId   := NULLIF(parameter ->> 'nLoadfileid', '')::uuid;
    jRows := COALESCE(et_upload17_jsonb(parameter -> 'jRows'), '[]'::jsonb);
    bLast := COALESCE(NULLIF(parameter ->> 'bLast', '')::boolean, false);
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vUser IS NULL OR vId IS NULL OR jsonb_typeof(jRows) <> 'array') THEN
    cRefusal := 'The request is not valid.';
  END IF;
  IF cRefusal IS NULL AND (jsonb_array_length(jRows) > maxPerCall OR (jsonb_array_length(jRows) = 0 AND NOT bLast)) THEN
    cRefusal := format('Send between 1 and %s rows at a time.', maxPerCall);
  END IF;
  IF cRefusal IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('upload17-lf:' || vId::text));
    SELECT l."nCaseid", l."nSectionid", l."nUPid", l."nOwnerid", l."cStatus", l."nRows" INTO lf
      FROM "UploadLoadFile" l WHERE l."nLoadfileid" = vId;
    IF NOT FOUND THEN
      cRefusal := 'Load file not found.';
    ELSIF lf."nOwnerid" IS DISTINCT FROM vUser THEN
      cRefusal := 'Only the person who started this upload can have its load file checked.';
    ELSIF NOT et_upload17_member(vUser, lf."nCaseid") THEN
      cRefusal := 'Case access required.';
    ELSIF lf."cStatus" NOT IN ('received', 'checked', 'review') THEN
      cRefusal := 'This load file can no longer be checked.';
    END IF;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT count(*) INTO nHave FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId;
    IF nHave <> lf."nRows" THEN
      cRefusal := format('Only %s of the %s rows have been received; the load file cannot be checked yet.', nHave, lf."nRows");
    END IF;
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _ulm17 (o int, rowno int, m text, udid uuid, epath text, folder uuid, cands jsonb) ON COMMIT DROP;
  TRUNCATE _ulm17;  -- this session's own temp table of this call, never a real table
  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _ulm17
      SELECT x.o::int, (x.e ->> 'nRowno')::int, NULLIF(btrim(x.e ->> 'cMatch'), ''),
             NULLIF(x.e ->> 'nUDid', '')::uuid, NULLIF(x.e ->> 'cEntryPath', ''), NULLIF(x.e ->> 'nBundleid', '')::uuid,
             CASE WHEN x.e -> 'jCandidates' IS NULL OR jsonb_typeof(x.e -> 'jCandidates') = 'null' THEN NULL
                  WHEN jsonb_typeof(x.e -> 'jCandidates') = 'string' THEN (x.e ->> 'jCandidates')::jsonb
                  ELSE x.e -> 'jCandidates' END
        FROM jsonb_array_elements(jRows) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'A row of the list is not valid.';
    END;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT format('Item %s: %s', t.o, t.why) INTO cRefusal FROM (
      SELECT m.o, 1 AS k, 'the row is not in this load file.' AS why FROM _ulm17 m
       WHERE m.rowno IS NULL OR NOT EXISTS (SELECT 1 FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId AND s."nRowno" = m.rowno)
      UNION ALL
      SELECT m.o, 2, 'the same row is listed twice.' FROM _ulm17 m
       WHERE EXISTS (SELECT 1 FROM _ulm17 q WHERE q.rowno = m.rowno AND q.o <> m.o)
      UNION ALL
      SELECT m.o, 3, 'the match result is not known.' FROM _ulm17 m
       WHERE m.m IS NULL OR m.m NOT IN ('exact', 'suggested', 'ambiguous', 'unmatched', 'conflict')
      UNION ALL
      SELECT m.o, 4, 'an exact or suggested match needs one file or folder.' FROM _ulm17 m
       WHERE m.m IN ('exact', 'suggested') AND ((m.udid IS NULL) = (m.folder IS NULL) OR m.cands IS NOT NULL)
      UNION ALL
      SELECT m.o, 5, 'this result cannot name a file or folder.' FROM _ulm17 m
       WHERE m.m IN ('ambiguous', 'unmatched', 'conflict') AND (m.udid IS NOT NULL OR m.folder IS NOT NULL OR m.epath IS NOT NULL)
      UNION ALL
      SELECT m.o, 6, 'a possible match needs a list of at least 2 candidates.' FROM _ulm17 m
       WHERE m.m = 'ambiguous' AND (m.cands IS NULL OR jsonb_typeof(m.cands) <> 'array' OR jsonb_array_length(m.cands) < 2)
      UNION ALL
      SELECT m.o, 7, 'only a possible match has candidates.' FROM _ulm17 m
       WHERE m.m <> 'ambiguous' AND m.cands IS NOT NULL
      UNION ALL
      SELECT m.o, 8, 'the candidate list is too long.' FROM _ulm17 m WHERE length(m.cands::text) > 64000
      UNION ALL
      SELECT m.o, 9, 'the path inside the ZIP is too long or not valid.' FROM _ulm17 m
       WHERE m.epath IS NOT NULL AND (length(m.epath) > 2000 OR m.udid IS NULL)
      UNION ALL
      SELECT m.o, 10, 'the file is not in this upload.' FROM _ulm17 m
       WHERE m.udid IS NOT NULL AND NOT EXISTS (
             SELECT 1 FROM "UploadDetail" ud WHERE ud."nUDid" = m.udid AND ud."nUPid" = lf."nUPid"
                AND (m.epath IS NULL OR upper(ud."cType") = 'ZIP'))
      UNION ALL
      SELECT m.o, 11, 'the folder is not in the section of this upload.' FROM _ulm17 m
       WHERE m.folder IS NOT NULL AND NOT EXISTS (
             SELECT 1 FROM "BundleMaster" bm WHERE bm."nBundleid" = m.folder AND bm."nSectionid" = lf."nSectionid")
      UNION ALL
      SELECT m.o, 12, 'a candidate is not a file of this upload.' FROM _ulm17 m
       WHERE m.m = 'ambiguous' AND jsonb_typeof(m.cands) = 'array' AND EXISTS (
             SELECT 1 FROM jsonb_array_elements(m.cands) c
              WHERE jsonb_typeof(c) <> 'object'
                 OR (c ->> 'nUDid' IS NULL AND c ->> 'nBundleid' IS NULL)
                 OR (c ->> 'nUDid' IS NOT NULL AND NOT EXISTS (
                       SELECT 1 FROM "UploadDetail" ud WHERE ud."nUDid"::text = lower(c ->> 'nUDid') AND ud."nUPid" = lf."nUPid"))
                 OR (c ->> 'nBundleid' IS NOT NULL AND NOT EXISTS (
                       SELECT 1 FROM "BundleMaster" bm WHERE bm."nBundleid"::text = lower(c ->> 'nBundleid')
                          AND bm."nSectionid" = lf."nSectionid")))
      UNION ALL
      SELECT m.o, 13, 'a folder row is matched to a file, or a file row to a folder.' FROM _ulm17 m
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = m.rowno
       WHERE (m.folder IS NOT NULL AND NOT s."bFolder") OR (m.folder IS NULL AND m.udid IS NOT NULL AND m.epath IS NULL AND s."bFolder")
    ) t ORDER BY t.o, t.k LIMIT 1;
  END IF;
  IF cRefusal IS NULL AND bLast AND EXISTS (
       SELECT 1 FROM "UploadLoadFileRow" s
        WHERE s."nLoadfileid" = vId AND s."cMatch" IS NULL
          AND NOT EXISTS (SELECT 1 FROM _ulm17 m WHERE m.rowno = s."nRowno")) THEN
    cRefusal := 'Some rows of the load file have no match result yet. Nothing was saved.';
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  UPDATE "UploadLoadFileRow" s
     SET "cMatch" = m.m,
         "cDecision" = CASE m.m WHEN 'exact' THEN 'auto' WHEN 'suggested' THEN 'pending' WHEN 'ambiguous' THEN 'pending' END,
         "nUDid" = m.udid, "cEntryPath" = m.epath, "nBundleid" = m.folder, "jCandidates" = m.cands,
         "nDecisionUserid" = NULL, "dDecisionDt" = NULL
    FROM _ulm17 m
   WHERE s."nLoadfileid" = vId AND s."nRowno" = m.rowno;

  IF bLast THEN
    vStatus := CASE WHEN EXISTS (SELECT 1 FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId AND s."cDecision" = 'pending')
                    THEN 'review' ELSE 'checked' END;
  ELSE
    vStatus := 'received';   -- being checked
  END IF;
  UPDATE "UploadLoadFile" SET "cStatus" = vStatus, "dUpdateDt" = clock_timestamp() WHERE "nLoadfileid" = vId;

  OPEN ref FOR
    SELECT 1 AS msg, 'OK' AS value, vStatus AS "cStatus",
           count(*) FILTER (WHERE s."cMatch" = 'exact')::int     AS "nExact",
           count(*) FILTER (WHERE s."cMatch" = 'suggested')::int AS "nSuggested",
           count(*) FILTER (WHERE s."cMatch" = 'ambiguous')::int AS "nAmbiguous",
           count(*) FILTER (WHERE s."cMatch" = 'unmatched')::int AS "nUnmatched",
           count(*) FILTER (WHERE s."cMatch" = 'conflict')::int  AS "nConflict",
           count(*) FILTER (WHERE s."cMatch" IS NULL)::int       AS "nNotChecked"
      FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_decide
-- parameter: nMasterid (the person reviewing: the uploader), nLoadfileid, cSource ('upload-page' | 'processes'),
--   jRows: [{nRowno, cDecision ('confirmed' | 'chosen' | 'rejected'), nUDid?, cEntryPath?, nBundleid?}, ...] (0 to 5,000)
--     'confirmed' only for a suggested match; 'chosen' only for a possible match, and only one of its candidates;
--     'rejected' for either. Conflicts cannot be decided here (fix the Excel and choose it again, D12).
--   bConfirm: true = "Start upload" / "Confirm import": rows still pending become 'rejected' (not applied) and the load
--     file becomes 'confirmed'.
-- Answer: msg 1, cStatus, counts  |  msg -1, value.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_decide(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: load file decide (2026-12-17c)
  maxPerCall constant int := 5000;
  vUser uuid; vId uuid; vSource text; jRows jsonb; bConfirm boolean; lf record; vStatus text; nLeft int := 0;
  cRefusal text;
BEGIN
  BEGIN
    vUser    := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId      := NULLIF(parameter ->> 'nLoadfileid', '')::uuid;
    vSource  := COALESCE(NULLIF(btrim(parameter ->> 'cSource'), ''), 'upload-page');
    jRows    := COALESCE(et_upload17_jsonb(parameter -> 'jRows'), '[]'::jsonb);
    bConfirm := COALESCE(NULLIF(parameter ->> 'bConfirm', '')::boolean, false);
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vUser IS NULL OR vId IS NULL OR jsonb_typeof(jRows) <> 'array'
                           OR vSource NOT IN ('upload-page', 'processes')) THEN
    cRefusal := 'The request is not valid.';
  END IF;
  IF cRefusal IS NULL AND (jsonb_array_length(jRows) > maxPerCall OR (jsonb_array_length(jRows) = 0 AND NOT bConfirm)) THEN
    cRefusal := format('Send between 1 and %s rows at a time.', maxPerCall);
  END IF;
  IF cRefusal IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('upload17-lf:' || vId::text));
    SELECT l."nCaseid", l."nUPid", l."nOwnerid", l."cStatus" INTO lf FROM "UploadLoadFile" l WHERE l."nLoadfileid" = vId;
    IF NOT FOUND THEN
      cRefusal := 'Load file not found.';
    ELSIF lf."nOwnerid" IS DISTINCT FROM vUser THEN
      cRefusal := 'Only the person who started this upload can review its load file.';
    ELSIF NOT et_upload17_member(vUser, lf."nCaseid") THEN
      cRefusal := 'Case access required.';
    ELSIF lf."cStatus" NOT IN ('checked', 'review') THEN
      cRefusal := 'This load file is not waiting for a review.';
    END IF;
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _uld17 (o int, rowno int, d text, udid uuid, epath text, folder uuid) ON COMMIT DROP;
  TRUNCATE _uld17;  -- this session's own temp table of this call, never a real table
  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _uld17
      SELECT x.o::int, (x.e ->> 'nRowno')::int, NULLIF(btrim(x.e ->> 'cDecision'), ''),
             NULLIF(x.e ->> 'nUDid', '')::uuid, NULLIF(x.e ->> 'cEntryPath', ''), NULLIF(x.e ->> 'nBundleid', '')::uuid
        FROM jsonb_array_elements(jRows) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'A row of the list is not valid.';
    END;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT format('Item %s: %s', t.o, t.why) INTO cRefusal FROM (
      SELECT d.o, 1 AS k, 'the row is not in this load file.' AS why FROM _uld17 d
       WHERE d.rowno IS NULL OR NOT EXISTS (SELECT 1 FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId AND s."nRowno" = d.rowno)
      UNION ALL
      SELECT d.o, 2, 'the same row is listed twice.' FROM _uld17 d
       WHERE EXISTS (SELECT 1 FROM _uld17 q WHERE q.rowno = d.rowno AND q.o <> d.o)
      UNION ALL
      SELECT d.o, 3, 'the decision is not known.' FROM _uld17 d
       WHERE d.d IS NULL OR d.d NOT IN ('confirmed', 'chosen', 'rejected')
      UNION ALL
      SELECT d.o, 4, 'only a suggested match can be confirmed.' FROM _uld17 d
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = d.rowno
       WHERE d.d = 'confirmed' AND s."cMatch" IS DISTINCT FROM 'suggested'
      UNION ALL
      SELECT d.o, 5, 'a file can only be chosen for a row with several possible matches.' FROM _uld17 d
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = d.rowno
       WHERE d.d = 'chosen' AND s."cMatch" IS DISTINCT FROM 'ambiguous'
      UNION ALL
      SELECT d.o, 6, 'only a suggested or possible match can be decided here.' FROM _uld17 d
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = d.rowno
       WHERE d.d = 'rejected' AND COALESCE(s."cMatch", '') NOT IN ('suggested', 'ambiguous')
      UNION ALL
      SELECT d.o, 9, 'a chosen match must name a file or a folder.' FROM _uld17 d
       WHERE d.d = 'chosen' AND d.udid IS NULL AND d.folder IS NULL
      UNION ALL
      SELECT d.o, 7, 'the file chosen is not one of the candidates of this row.' FROM _uld17 d
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = d.rowno
       WHERE d.d = 'chosen' AND NOT EXISTS (
             SELECT 1 FROM jsonb_array_elements(s."jCandidates") c
              WHERE lower(c ->> 'nUDid') IS NOT DISTINCT FROM d.udid::text
                AND (c ->> 'cEntryPath') IS NOT DISTINCT FROM d.epath
                AND lower(c ->> 'nBundleid') IS NOT DISTINCT FROM d.folder::text)
      UNION ALL
      SELECT d.o, 8, 'only a chosen file names a file.' FROM _uld17 d
       WHERE d.d <> 'chosen' AND (d.udid IS NOT NULL OR d.epath IS NOT NULL OR d.folder IS NOT NULL)
    ) t ORDER BY t.o, t.k LIMIT 1;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  UPDATE "UploadLoadFileRow" s
     SET "cDecision" = d.d,
         "nUDid"      = CASE WHEN d.d = 'chosen' THEN d.udid   ELSE s."nUDid" END,
         "cEntryPath" = CASE WHEN d.d = 'chosen' THEN d.epath  ELSE s."cEntryPath" END,
         "nBundleid"  = CASE WHEN d.d = 'chosen' THEN d.folder ELSE s."nBundleid" END,
         "nDecisionUserid" = vUser, "dDecisionDt" = clock_timestamp()
    FROM _uld17 d
   WHERE s."nLoadfileid" = vId AND s."nRowno" = d.rowno;

  INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nUDid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
  SELECT lf."nCaseid", lf."nUPid", CASE WHEN d.d = 'chosen' THEN d.udid ELSE s."nUDid" END, vUser, lf."nOwnerid", vSource,
         CASE d.d WHEN 'confirmed' THEN 'match_confirmed' WHEN 'chosen' THEN 'match_chosen' ELSE 'match_rejected' END,
         jsonb_strip_nulls(jsonb_build_object('nLoadfileid', vId, 'nRowno', d.rowno, 'cMatch', s."cMatch",
           'nUDid', CASE WHEN d.d = 'chosen' THEN d.udid ELSE s."nUDid" END,
           'cEntryPath', CASE WHEN d.d = 'chosen' THEN d.epath ELSE s."cEntryPath" END,
           'nBundleid', CASE WHEN d.d = 'chosen' THEN d.folder ELSE s."nBundleid" END))
    FROM _uld17 d
    JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = d.rowno
   ORDER BY d.o;

  IF bConfirm THEN
    UPDATE "UploadLoadFileRow" SET "cDecision" = 'rejected', "nDecisionUserid" = vUser, "dDecisionDt" = clock_timestamp()
     WHERE "nLoadfileid" = vId AND "cDecision" = 'pending';
    GET DIAGNOSTICS nLeft = ROW_COUNT;
    UPDATE "UploadLoadFile" SET "cStatus" = 'confirmed', "nConfirmUserid" = vUser, "dConfirmDt" = clock_timestamp(),
                                "dUpdateDt" = clock_timestamp()
     WHERE "nLoadfileid" = vId;
    INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
    SELECT lf."nCaseid", lf."nUPid", vUser, lf."nOwnerid", vSource, 'import_confirmed',
           jsonb_build_object('nLoadfileid', vId, 'nNotReviewed', nLeft,
             'nAuto',      count(*) FILTER (WHERE s."cDecision" = 'auto'),
             'nConfirmed', count(*) FILTER (WHERE s."cDecision" = 'confirmed'),
             'nChosen',    count(*) FILTER (WHERE s."cDecision" = 'chosen'),
             'nRejected',  count(*) FILTER (WHERE s."cDecision" = 'rejected'),
             'nUnmatched', count(*) FILTER (WHERE s."cMatch" = 'unmatched'),
             'nConflict',  count(*) FILTER (WHERE s."cMatch" = 'conflict'))
      FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId;
    vStatus := 'confirmed';
  ELSE
    vStatus := CASE WHEN EXISTS (SELECT 1 FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId AND s."cDecision" = 'pending')
                    THEN 'review' ELSE 'checked' END;
    UPDATE "UploadLoadFile" SET "cStatus" = vStatus, "dUpdateDt" = clock_timestamp() WHERE "nLoadfileid" = vId;
  END IF;

  OPEN ref FOR
    SELECT 1 AS msg, 'OK' AS value, vStatus AS "cStatus", nLeft AS "nNotReviewed",
           count(*) FILTER (WHERE s."cDecision" = 'pending')::int   AS "nPending",
           count(*) FILTER (WHERE s."cDecision" = 'confirmed')::int AS "nConfirmed",
           count(*) FILTER (WHERE s."cDecision" = 'chosen')::int    AS "nChosen",
           count(*) FILTER (WHERE s."cDecision" = 'rejected')::int  AS "nRejected"
      FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_applied
-- parameter: nMasterid (the uploader, on whose behalf the details were written), nLoadfileid, bLast,
--   jResults: [{nRowno, nBundledetailid? | nBundleid?, cResult, cMessage?, nBlogid?, jChanges?}, ...] (0 to 5,000)
--   jChanges = [{field, old, new}, ...] as written (old -> new), copied into the audit log for 'applied'.
-- 'applied' / 'unchanged' only for rows whose match was accepted (auto, confirmed, chosen); the document must be one of
-- THIS batch (et_upload17_doc_in_batch), a folder one of the batch's section. Repeating an identical result is ignored.
-- Answer: msg 1, nAdded, nAlready, cStatus  |  msg -1, value.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_applied(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: load file applied (2026-12-17c)
  maxPerCall constant int := 5000;
  vUser uuid; vId uuid; jRes jsonb; bLast boolean; lf record; vStatus text; nAdded int := 0; nTotal int; cRefusal text;
BEGIN
  BEGIN
    vUser := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId   := NULLIF(parameter ->> 'nLoadfileid', '')::uuid;
    jRes  := COALESCE(et_upload17_jsonb(parameter -> 'jResults'), '[]'::jsonb);
    bLast := COALESCE(NULLIF(parameter ->> 'bLast', '')::boolean, false);
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vUser IS NULL OR vId IS NULL OR jsonb_typeof(jRes) <> 'array') THEN
    cRefusal := 'The request is not valid.';
  END IF;
  IF cRefusal IS NULL AND (jsonb_array_length(jRes) > maxPerCall OR (jsonb_array_length(jRes) = 0 AND NOT bLast)) THEN
    cRefusal := format('Send between 1 and %s results at a time.', maxPerCall);
  END IF;
  IF cRefusal IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('upload17-lf:' || vId::text));
    SELECT l."nCaseid", l."nSectionid", l."nUPid", l."nOwnerid", l."cStatus" INTO lf
      FROM "UploadLoadFile" l WHERE l."nLoadfileid" = vId;
    IF NOT FOUND THEN
      cRefusal := 'Load file not found.';
    ELSIF lf."nOwnerid" IS DISTINCT FROM vUser THEN
      cRefusal := 'Details are written only on behalf of the person who started this upload.';
    ELSIF NOT et_upload17_member(vUser, lf."nCaseid") THEN
      cRefusal := 'Case access required.';
    ELSIF lf."cStatus" NOT IN ('confirmed', 'applying') THEN
      cRefusal := 'Details from this load file are written only after the import is confirmed.';
    END IF;
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _ula17 (o int, rowno int, doc uuid, folder uuid, res text, msg text, blog uuid, changes jsonb,
                                          fresh boolean) ON COMMIT DROP;
  TRUNCATE _ula17;  -- this session's own temp table of this call, never a real table
  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _ula17 (o, rowno, doc, folder, res, msg, blog, changes)
      SELECT x.o::int, (x.e ->> 'nRowno')::int, NULLIF(x.e ->> 'nBundledetailid', '')::uuid,
             NULLIF(x.e ->> 'nBundleid', '')::uuid, NULLIF(btrim(x.e ->> 'cResult'), ''), NULLIF(x.e ->> 'cMessage', ''),
             NULLIF(x.e ->> 'nBlogid', '')::uuid,
             CASE WHEN x.e -> 'jChanges' IS NULL OR jsonb_typeof(x.e -> 'jChanges') = 'null' THEN NULL
                  WHEN jsonb_typeof(x.e -> 'jChanges') = 'string' THEN (x.e ->> 'jChanges')::jsonb
                  ELSE x.e -> 'jChanges' END
        FROM jsonb_array_elements(jRes) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'A result of the list is not valid.';
    END;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT format('Item %s: %s', t.o, t.why) INTO cRefusal FROM (
      SELECT a.o, 1 AS k, 'the row is not in this load file.' AS why FROM _ula17 a
       WHERE a.rowno IS NULL OR NOT EXISTS (SELECT 1 FROM "UploadLoadFileRow" s WHERE s."nLoadfileid" = vId AND s."nRowno" = a.rowno)
      UNION ALL
      SELECT a.o, 2, 'name either a document or a folder.' FROM _ula17 a WHERE (a.doc IS NULL) = (a.folder IS NULL)
      UNION ALL
      SELECT a.o, 3, 'the result is not known.' FROM _ula17 a
       WHERE a.res IS NULL OR a.res NOT IN ('applied', 'unchanged', 'refused', 'skipped', 'failed')
      UNION ALL
      SELECT a.o, 4, 'the message is too long.' FROM _ula17 a WHERE length(a.msg) > 1000
      UNION ALL
      SELECT a.o, 5, 'the list of changes is not valid.' FROM _ula17 a
       WHERE a.changes IS NOT NULL AND (jsonb_typeof(a.changes) <> 'array' OR length(a.changes::text) > 32000)
      UNION ALL
      SELECT a.o, 6, 'the document is not one of this upload.' FROM _ula17 a
       WHERE a.doc IS NOT NULL AND (et_upload17_doc_case(a.doc) IS DISTINCT FROM lf."nCaseid" OR NOT et_upload17_doc_in_batch(a.doc, lf."nUPid"))
      UNION ALL
      SELECT a.o, 7, 'the folder is not in the section of this upload.' FROM _ula17 a
       WHERE a.folder IS NOT NULL AND NOT EXISTS (
             SELECT 1 FROM "BundleMaster" bm WHERE bm."nBundleid" = a.folder AND bm."nSectionid" = lf."nSectionid")
      UNION ALL
      SELECT a.o, 8, 'details are written only for an accepted match.' FROM _ula17 a
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = a.rowno
       WHERE a.res IN ('applied', 'unchanged') AND COALESCE(s."cDecision", '') NOT IN ('auto', 'confirmed', 'chosen')
      UNION ALL
      SELECT a.o, 9, 'a folder result for a file row, or a document result for a folder row.' FROM _ula17 a
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = a.rowno
       WHERE (a.folder IS NOT NULL) <> s."bFolder"
      UNION ALL
      -- the document must come from the very file the row was matched to: its upload row, or a stored file of that
      -- upload row (ZIP entry, converted PDF of D13, replacement)
      SELECT a.o, 10, 'the document did not come from the file this row was matched to.' FROM _ula17 a
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = a.rowno
       WHERE a.doc IS NOT NULL AND a.res IN ('applied', 'unchanged') AND NOT (
             EXISTS (SELECT 1 FROM "UploadDetail" ud WHERE ud."nUDid" = s."nUDid" AND ud."nBundledetailid" = a.doc)
          OR EXISTS (SELECT 1 FROM "UploadStoredFile" sf WHERE sf."nUDid" = s."nUDid" AND sf."nBundledetailid" = a.doc))
      UNION ALL
      SELECT a.o, 11, 'the folder is not the folder this row was matched to.' FROM _ula17 a
        JOIN "UploadLoadFileRow" s ON s."nLoadfileid" = vId AND s."nRowno" = a.rowno
       WHERE a.folder IS NOT NULL AND a.res IN ('applied', 'unchanged') AND s."nBundleid" IS NOT NULL
         AND a.folder <> s."nBundleid"
      UNION ALL
      SELECT a.o, 12, 'the same row and target are listed twice.' FROM _ula17 a
       WHERE EXISTS (SELECT 1 FROM _ula17 q WHERE q.o <> a.o AND q.rowno = a.rowno
                        AND q.doc IS NOT DISTINCT FROM a.doc AND q.folder IS NOT DISTINCT FROM a.folder)
    ) t ORDER BY t.o, t.k LIMIT 1;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  -- A result identical to one already recorded (same row, target, result and Batch file log) is a repeat: ignored.
  UPDATE _ula17 a SET fresh = NOT EXISTS (
    SELECT 1 FROM "UploadLoadFileApply" p
     WHERE p."nLoadfileid" = vId AND p."nRowno" = a.rowno
       AND p."nBundledetailid" IS NOT DISTINCT FROM a.doc AND p."nBundleid" IS NOT DISTINCT FROM a.folder
       AND p."cResult" = a.res AND p."nBlogid" IS NOT DISTINCT FROM a.blog);
  SELECT count(*) INTO nTotal FROM _ula17;
  INSERT INTO "UploadLoadFileApply" ("nLoadfileid", "nRowno", "nBundledetailid", "nBundleid", "cResult", "cMessage", "nBlogid", "nUserid")
  SELECT vId, a.rowno, a.doc, a.folder, a.res, a.msg, a.blog, vUser FROM _ula17 a WHERE a.fresh ORDER BY a.o;
  GET DIAGNOSTICS nAdded = ROW_COUNT;
  INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nBundledetailid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
  SELECT lf."nCaseid", lf."nUPid", a.doc, vUser, lf."nOwnerid", 'upload-app', 'details_applied',
         jsonb_strip_nulls(jsonb_build_object('nLoadfileid', vId, 'nRowno', a.rowno, 'nBundleid', a.folder,
           'nBlogid', a.blog, 'changes', a.changes))
    FROM _ula17 a
   WHERE a.fresh AND a.res = 'applied'
   ORDER BY a.o;

  vStatus := CASE WHEN bLast THEN 'done' ELSE 'applying' END;
  UPDATE "UploadLoadFile" SET "cStatus" = vStatus, "dUpdateDt" = clock_timestamp(),
                              "dEndDt" = CASE WHEN bLast THEN clock_timestamp() ELSE "dEndDt" END
   WHERE "nLoadfileid" = vId;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, nAdded AS "nAdded", greatest(nTotal - nAdded, 0) AS "nAlready", vStatus AS "cStatus";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_get
-- parameter: cView ('all' | 'case' | 'own', decided by coreapi), nCaseid, nMasterid, and nLoadfileid, or nUPid (then
--   the newest version). Answer: the header (with cPath / cVersion for "Download load file") and the counts.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_get(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: load file get (2026-12-17c)
  vView text; vCase uuid; vMaster uuid; vId uuid; vBatch uuid;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId     := NULLIF(parameter ->> 'nLoadfileid', '')::uuid;
    vBatch  := NULLIF(parameter ->> 'nUPid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView := parameter ->> 'cView';
  IF vView IS NULL OR vView NOT IN ('all', 'case', 'own') OR (vId IS NULL AND vBatch IS NULL) THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    WITH l AS (
      SELECT x.* FROM "UploadLoadFile" x
       WHERE (vId IS NULL OR x."nLoadfileid" = vId) AND (vBatch IS NULL OR x."nUPid" = vBatch)
         AND CASE vView
               WHEN 'all'  THEN (vCase IS NULL OR x."nCaseid" = vCase)
               WHEN 'case' THEN vCase IS NOT NULL AND x."nCaseid" = vCase
               WHEN 'own'  THEN vCase IS NOT NULL AND vMaster IS NOT NULL AND x."nCaseid" = vCase AND x."nOwnerid" = vMaster
               ELSE false
             END
       ORDER BY x."nVersion" DESC
       LIMIT 1
    )
    SELECT 1 AS msg, l."nLoadfileid", l."nCaseid", l."nSectionid", l."nUPid", l."nVersion", l."cName", l."cType",
           l."cSource", l."cInnerPath", l."cPath", l."cVersion", l."nBytes", l."cSha256", l."nRows", l."jColumns",
           l."cPathPrefix", l."cStatus", l."nOwnerid", l."nConfirmUserid", l."dConfirmDt", l."dCreateDt", l."dUpdateDt",
           l."dEndDt",
           (SELECT count(*) FROM "UploadLoadFileRow" r WHERE r."nLoadfileid" = l."nLoadfileid")::int AS "nReceived",
           (SELECT jsonb_object_agg(k, n) FROM (
              SELECT COALESCE(r."cMatch", 'not_checked') AS k, count(*) AS n
                FROM "UploadLoadFileRow" r WHERE r."nLoadfileid" = l."nLoadfileid" GROUP BY 1) m) AS "jMatch",
           (SELECT jsonb_object_agg(k, n) FROM (
              SELECT COALESCE(r."cDecision", 'none') AS k, count(*) AS n
                FROM "UploadLoadFileRow" r WHERE r."nLoadfileid" = l."nLoadfileid" GROUP BY 1) d) AS "jDecision",
           (SELECT jsonb_object_agg(k, n) FROM (
              SELECT z."cResult" AS k, count(*) AS n FROM (
                SELECT DISTINCT ON (p."nRowno", p."nBundledetailid", p."nBundleid") p."cResult"
                  FROM "UploadLoadFileApply" p WHERE p."nLoadfileid" = l."nLoadfileid"
                 ORDER BY p."nRowno", p."nBundledetailid", p."nBundleid", p."nApplyid" DESC) z
               GROUP BY 1) a) AS "jApplied"
      FROM l;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_rows
-- parameter: cView, nCaseid, nMasterid, nLoadfileid (required); optional cMatch, cDecision, cResult filters;
--   nPage, nPageSize (1 to 1,000, default 200). In row order, each row with its latest result per target.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_rows(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: load file rows (2026-12-17c)
  vView text; vCase uuid; vMaster uuid; vId uuid; vMatch text; vDecision text; vResult text; vPage int; vSize int;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId     := NULLIF(parameter ->> 'nLoadfileid', '')::uuid;
    vPage   := greatest(COALESCE(NULLIF(parameter ->> 'nPage', '')::int, 1), 1);
    vSize   := least(greatest(COALESCE(NULLIF(parameter ->> 'nPageSize', '')::int, 200), 1), 1000);
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView     := parameter ->> 'cView';
  vMatch    := NULLIF(btrim(parameter ->> 'cMatch'), '');
  vDecision := NULLIF(btrim(parameter ->> 'cDecision'), '');
  vResult   := NULLIF(btrim(parameter ->> 'cResult'), '');
  IF vView IS NULL OR vView NOT IN ('all', 'case', 'own') OR vId IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM "UploadLoadFile" x
                  WHERE x."nLoadfileid" = vId
                    AND CASE vView
                          WHEN 'all'  THEN (vCase IS NULL OR x."nCaseid" = vCase)
                          WHEN 'case' THEN vCase IS NOT NULL AND x."nCaseid" = vCase
                          WHEN 'own'  THEN vCase IS NOT NULL AND vMaster IS NOT NULL AND x."nCaseid" = vCase AND x."nOwnerid" = vMaster
                          ELSE false
                        END) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Load file not found.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, r."nRowno", r."jValues", r."bFolder", r."cPathKey", r."cMatch", r."cDecision", r."nUDid",
           r."cEntryPath", r."nBundleid", r."jCandidates", r."nDecisionUserid", r."dDecisionDt",
           (SELECT COALESCE(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                     'nBundledetailid', z."nBundledetailid", 'nBundleid', z."nBundleid", 'cResult', z."cResult",
                     'cMessage', z."cMessage", 'nBlogid', z."nBlogid", 'dAppliedDt', z."dAppliedDt"))), '[]'::jsonb)
              FROM (SELECT DISTINCT ON (p."nBundledetailid", p."nBundleid") p.*
                      FROM "UploadLoadFileApply" p
                     WHERE p."nLoadfileid" = r."nLoadfileid" AND p."nRowno" = r."nRowno"
                     ORDER BY p."nBundledetailid", p."nBundleid", p."nApplyid" DESC) z) AS "jResults",
           count(*) OVER ()::int AS "nResultTotal"
      FROM "UploadLoadFileRow" r
     WHERE r."nLoadfileid" = vId
       AND (vMatch IS NULL OR COALESCE(r."cMatch", 'not_checked') = vMatch)
       AND (vDecision IS NULL OR COALESCE(r."cDecision", 'none') = vDecision)
       AND (vResult IS NULL OR EXISTS (SELECT 1 FROM "UploadLoadFileApply" p
                                        WHERE p."nLoadfileid" = r."nLoadfileid" AND p."nRowno" = r."nRowno"
                                          AND p."cResult" = vResult))
     ORDER BY r."nRowno"
     LIMIT vSize OFFSET (vPage - 1) * vSize;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
DO $c$
BEGIN
  IF (SELECT count(*) FROM pg_trigger t
       WHERE t.tgenabled = 'O' AND t.tgname IN ('trg_uploadloadfile_keep', 'trg_uploadloadfile_no_truncate',
             'trg_uploadloadfilerow_keep', 'trg_uploadloadfilerow_no_truncate',
             'trg_uploadloadfileapply_no_change', 'trg_uploadloadfileapply_no_truncate')) <> 6 THEN
    RAISE EXCEPTION 'Check failed: the 6 guard triggers of the load-file tables are not all in place and enabled.';
  END IF;
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%upload17%'
        AND p.proname IN ('fn_upload_keep_columns', 'et_upload17_doc_in_batch', 'et_upload_loadfile_add',
                          'et_upload_loadfile_rows_add', 'et_upload_loadfile_match', 'et_upload_loadfile_decide',
                          'et_upload_loadfile_applied', 'et_upload_loadfile_get', 'et_upload_loadfile_rows')) <> 9 THEN
    RAISE EXCEPTION 'Check failed: not all 9 functions of this script are in place.';
  END IF;
END
$c$;

COMMIT;
