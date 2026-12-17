-- =====================================================================================================================
-- DRAFT 2026-12-17. NOT APPLIED anywhere. Needs the owner's yes before it is applied on the isolated test copy, and
-- again before production (etabella_tech_uuid). Requires 2026-12-17a (fn_upload_append_only, et_upload17_* helpers).
-- Plan: qa-reports/upload-redesign-2026-12-17/PLAN.md section 9 G1 (and 7.6 "rows reach only documents of this
-- upload"). Plain-English guide: docs/upload-redesign-2026-12-17/DB-DRAFTS.md (change 2).
--
-- SHA-256 of every file the upload stores (G1 audit). One row per stored object: the document file of a plain upload,
-- the ZIP itself, each document unpacked from a ZIP, and the PDF made from an uploaded file. Each row says which batch
-- (and upload file) it came from, which document it belongs to, where it is stored (bucket key and version), its size
-- and its SHA-256, worked out by the upload app from the bytes it actually stored. APPEND-ONLY (trigger).
-- The same rows are the proof that a document came from a given batch: ZIP entries have no UploadDetail row of their
-- own, so 2026-12-17c checks "this document belongs to this upload" here.
--
-- NEW table      "UploadStoredFile"  (+ guard triggers trg_uploadstoredfile_no_change / _no_truncate)
-- NEW procedures (parameter json, ref refcursor):
--   et_upload_stored_add   written by the upload app, server side only. Up to 5,000 files per call, all or nothing.
--                          Checks: batch in the case, every upload file in the batch, every document in the case,
--                          checksum format, a ZIP is not a document. Recording the same object again with the same
--                          checksum and size changes nothing (safe to repeat); a DIFFERENT checksum or size for an
--                          object already recorded is refused (integrity alarm: the caller logs 'checksum_mismatch').
--                          The owner recorded is always the batch's starter from "UploadMaster", never a parameter.
--   et_upload_stored_list  read by coreapi; cView as Processes ('own' = batches the person started).
-- NOT CHOSEN: a new column on "UploadDetail" or "BDAttributes". ZIP entries have no UploadDetail row, a document can
--   have several stored files over time (original, converted copy, replacement), and both are busy shared tables.
-- No foreign key to UploadMaster / UploadDetail / BundleDetail (same reason as 2026-12-17a: existing deletes).
-- Nothing in this script changes or deletes an existing row. No existing table or procedure is changed.
-- Re-runnable. Refuses any database but etabella_tech_uuid and the test ones.
-- ROLLBACK: ..._rollback.sql (drops the 2 procedures; the table and its rows are KEPT).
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
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%upload17%'
        AND p.proname IN ('fn_upload_append_only', 'et_upload17_jsonb', 'et_upload17_member', 'et_upload17_doc_case')) <> 4 THEN
    RAISE EXCEPTION 'Apply 2026-12-17a (upload audit log) first.';
  END IF;
  IF to_regclass('public."UploadStoredFile"') IS NOT NULL
     AND obj_description(to_regclass('public."UploadStoredFile"'), 'pg_class') IS DISTINCT FROM 'upload17b: SHA-256 of every file the upload stores (G1), append-only' THEN
    RAISE EXCEPTION 'A table "UploadStoredFile" exists and is not this migration''s. Stop and compare first.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
               AND p.proname IN ('et_upload_stored_add', 'et_upload_stored_list') AND p.prosrc NOT LIKE '%upload17%') THEN
    RAISE EXCEPTION 'A procedure with one of this script''s names exists and is not this migration''s. Stop and compare first.';
  END IF;
END
$pre$;

BEGIN;

CREATE TABLE IF NOT EXISTS public."UploadStoredFile" (
  "nStoredid"       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  "nCaseid"         uuid NOT NULL,
  "nUPid"           uuid NOT NULL,                -- the batch (UploadMaster)
  "nUDid"           uuid,                         -- the upload file (UploadDetail); ZIP entries carry the ZIP's row
  "nBundledetailid" uuid,                         -- the document; NULL only for the ZIP itself (not a document)
  "cRole"           varchar(10) NOT NULL CHECK ("cRole" IN ('document', 'zip', 'zipentry', 'converted')),
  "cPath"           varchar(500) NOT NULL,        -- storage key in the bucket, as BundleDetail."cPath"
  "cVersion"        varchar(200),                 -- storage version id when the bucket gives one (as BDAttributes."cFVer")
  "nBytes"          bigint NOT NULL CHECK ("nBytes" >= 0),
  "cSha256"         char(64) NOT NULL CHECK ("cSha256" ~ '^[0-9a-f]{64}$'),
  "nOwnerid"        uuid,                         -- who started the batch (UploadMaster."nUserid")
  "dCreateDt"       timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "UploadStoredFile_zip_is_not_a_document" CHECK (("cRole" = 'zip') = ("nBundledetailid" IS NULL))
);
COMMENT ON TABLE public."UploadStoredFile" IS 'upload17b: SHA-256 of every file the upload stores (G1), append-only';

-- One row per stored object version: a repeat is recognised, a different checksum for the same object is refused.
CREATE UNIQUE INDEX IF NOT EXISTS "UploadStoredFile_object" ON public."UploadStoredFile" ("cPath", (COALESCE("cVersion", '')));
CREATE INDEX IF NOT EXISTS "UploadStoredFile_document" ON public."UploadStoredFile" ("nBundledetailid", "nStoredid") WHERE "nBundledetailid" IS NOT NULL;
CREATE INDEX IF NOT EXISTS "UploadStoredFile_batch"    ON public."UploadStoredFile" ("nUPid", "nStoredid");
CREATE INDEX IF NOT EXISTS "UploadStoredFile_case"     ON public."UploadStoredFile" ("nCaseid", "dCreateDt" DESC);

DO $t$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadStoredFile"'::regclass AND tgname = 'trg_uploadstoredfile_no_change') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadstoredfile_no_change BEFORE UPDATE OR DELETE ON public."UploadStoredFile"
      FOR EACH ROW EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadStoredFile"'::regclass AND tgname = 'trg_uploadstoredfile_no_truncate') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadstoredfile_no_truncate BEFORE TRUNCATE ON public."UploadStoredFile"
      FOR EACH STATEMENT EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
END
$t$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_stored_add
-- parameter: nCaseid, nUPid (both required),
--   jFiles: [{nUDid?, nBundledetailid?, cRole, cPath, cVersion?, nBytes, cSha256}, ...]  (1 to 5,000)
-- Answer: msg 1, nAdded (new rows), nAlready (identical rows already there)  |  msg -1, value (nothing written).
CREATE OR REPLACE FUNCTION public.et_upload_stored_add(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: stored file add (2026-12-17b)
  maxFiles constant int := 5000;
  vCase uuid; vBatch uuid; jFiles jsonb; vBatchCase uuid; vOwner uuid;
  nAdded int := 0; nTotal int; cName text; cRefusal text;
BEGIN
  BEGIN
    vCase  := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vBatch := NULLIF(parameter ->> 'nUPid', '')::uuid;
    jFiles := et_upload17_jsonb(parameter -> 'jFiles');
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vCase IS NULL OR vBatch IS NULL OR jFiles IS NULL OR jsonb_typeof(jFiles) <> 'array') THEN
    cRefusal := 'The request is not valid.';
  END IF;
  IF cRefusal IS NULL AND (jsonb_array_length(jFiles) < 1 OR jsonb_array_length(jFiles) > maxFiles) THEN
    cRefusal := format('Send between 1 and %s files at a time.', maxFiles);
  END IF;
  IF cRefusal IS NULL THEN
    SELECT um."nCaseid", um."nUserid" INTO vBatchCase, vOwner FROM "UploadMaster" um WHERE um."nUPid" = vBatch;
    IF vBatchCase IS DISTINCT FROM vCase THEN
      cRefusal := 'This upload is not in this case.';
    END IF;
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _us17_f (o int, udid uuid, doc uuid, role text, path text, ver text, bytes bigint, sha text) ON COMMIT DROP;
  TRUNCATE _us17_f;  -- this session's own temp table of this call, never a real table
  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _us17_f
      SELECT x.o::int,
             NULLIF(x.e ->> 'nUDid', '')::uuid,
             NULLIF(x.e ->> 'nBundledetailid', '')::uuid,
             NULLIF(btrim(x.e ->> 'cRole'), ''),
             NULLIF(btrim(x.e ->> 'cPath'), ''),
             NULLIF(btrim(x.e ->> 'cVersion'), ''),
             (x.e ->> 'nBytes')::bigint,
             lower(btrim(x.e ->> 'cSha256'))
        FROM jsonb_array_elements(jFiles) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'A file of the list is not valid.';
    END;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT format('File %s: %s', t.o, t.why) INTO cRefusal FROM (
      SELECT f.o, 1 AS k, 'the role must be document, zip, zipentry or converted.' AS why FROM _us17_f f
       WHERE f.role IS NULL OR f.role NOT IN ('document', 'zip', 'zipentry', 'converted')
      UNION ALL
      SELECT f.o, 2, 'a ZIP is not a document, and every other file belongs to a document.' FROM _us17_f f
       WHERE (f.role = 'zip') <> (f.doc IS NULL)
      UNION ALL
      SELECT f.o, 3, 'the storage path is missing, too long or not valid.' FROM _us17_f f
       WHERE f.path IS NULL OR length(f.path) > 500 OR f.path LIKE '%..%' OR f.path LIKE '/%' OR position(E'\\' IN f.path) > 0
      UNION ALL
      SELECT f.o, 4, 'the storage version is too long.' FROM _us17_f f WHERE length(f.ver) > 200
      UNION ALL
      SELECT f.o, 5, 'the size is missing or negative.' FROM _us17_f f WHERE f.bytes IS NULL OR f.bytes < 0
      UNION ALL
      SELECT f.o, 6, 'the SHA-256 must be 64 hexadecimal characters.' FROM _us17_f f
       WHERE f.sha IS NULL OR f.sha !~ '^[0-9a-f]{64}$'
      UNION ALL
      SELECT f.o, 7, 'the upload file is not in this upload.' FROM _us17_f f
       WHERE f.udid IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "UploadDetail" ud WHERE ud."nUDid" = f.udid AND ud."nUPid" = vBatch)
      UNION ALL
      SELECT f.o, 8, 'the document is not in this case.' FROM _us17_f f
       WHERE f.doc IS NOT NULL AND et_upload17_doc_case(f.doc) IS DISTINCT FROM vCase
      UNION ALL
      SELECT f.o, 9, 'the same stored file is listed twice with different values.' FROM _us17_f f
       WHERE EXISTS (SELECT 1 FROM _us17_f g WHERE g.o <> f.o AND g.path = f.path AND COALESCE(g.ver, '') = COALESCE(f.ver, '')
                        AND (g.sha <> f.sha OR g.bytes <> f.bytes OR g.doc IS DISTINCT FROM f.doc OR g.role <> f.role))
    ) t ORDER BY t.o, t.k LIMIT 1;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT string_agg(DISTINCT f.path, ', ') INTO cName
      FROM _us17_f f
      JOIN "UploadStoredFile" s ON s."cPath" = f.path AND COALESCE(s."cVersion", '') = COALESCE(f.ver, '')
     WHERE s."cSha256" <> f.sha OR s."nBytes" <> f.bytes OR s."nBundledetailid" IS DISTINCT FROM f.doc OR s."nCaseid" <> vCase;
    IF cName IS NOT NULL THEN
      cRefusal := format('Already recorded with a different checksum, size or document: %s. Nothing was saved.', left(cName, 500));
    END IF;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  SELECT count(DISTINCT (f.path, COALESCE(f.ver, ''))) INTO nTotal FROM _us17_f f;
  BEGIN
    INSERT INTO "UploadStoredFile" ("nCaseid", "nUPid", "nUDid", "nBundledetailid", "cRole", "cPath", "cVersion",
                                    "nBytes", "cSha256", "nOwnerid")
    SELECT DISTINCT ON (f.path, COALESCE(f.ver, '')) vCase, vBatch, f.udid, f.doc, f.role, f.path, f.ver, f.bytes, f.sha, vOwner
      FROM _us17_f f
     ORDER BY f.path, COALESCE(f.ver, ''), f.o
    ON CONFLICT ("cPath", (COALESCE("cVersion", ''))) DO NOTHING;
    GET DIAGNOSTICS nAdded = ROW_COUNT;
    -- A call running at the same moment may have recorded one of these objects with other values: undo this call.
    SELECT string_agg(DISTINCT f.path, ', ') INTO cName
      FROM _us17_f f
      JOIN "UploadStoredFile" s ON s."cPath" = f.path AND COALESCE(s."cVersion", '') = COALESCE(f.ver, '')
     WHERE s."cSha256" <> f.sha OR s."nBytes" <> f.bytes OR s."nBundledetailid" IS DISTINCT FROM f.doc OR s."nCaseid" <> vCase;
    IF cName IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'upload17b: checksum mismatch';
    END IF;
  EXCEPTION WHEN raise_exception THEN
    OPEN ref FOR SELECT -1 AS msg,
      format('Already recorded with a different checksum, size or document: %s. Nothing was saved.', left(cName, 500)) AS value;
    RETURN ref;
  END;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, nAdded AS "nAdded", (nTotal - nAdded) AS "nAlready";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_stored_list
-- parameter: cView ('all' | 'case' | 'own', decided by coreapi), nCaseid, nMasterid, and nUPid or nBundledetailid
--   (one is required); nPage, nPageSize (1 to 1,000, default 200). Oldest first.
CREATE OR REPLACE FUNCTION public.et_upload_stored_list(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: stored file list (2026-12-17b)
  vView text; vCase uuid; vMaster uuid; vBatch uuid; vDoc uuid; vPage int; vSize int;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vBatch  := NULLIF(parameter ->> 'nUPid', '')::uuid;
    vDoc    := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
    vPage   := greatest(COALESCE(NULLIF(parameter ->> 'nPage', '')::int, 1), 1);
    vSize   := least(greatest(COALESCE(NULLIF(parameter ->> 'nPageSize', '')::int, 200), 1), 1000);
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView := parameter ->> 'cView';
  IF vView IS NULL OR vView NOT IN ('all', 'case', 'own') OR (vBatch IS NULL AND vDoc IS NULL) THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, s."nStoredid", s."nCaseid", s."nUPid", s."nUDid", s."nBundledetailid", s."cRole", s."cPath",
           s."cVersion", s."nBytes", s."cSha256", s."dCreateDt", count(*) OVER ()::int AS "nResultTotal"
      FROM "UploadStoredFile" s
     WHERE CASE vView
             WHEN 'all'  THEN (vCase IS NULL OR s."nCaseid" = vCase)
             WHEN 'case' THEN vCase IS NOT NULL AND s."nCaseid" = vCase
             WHEN 'own'  THEN vCase IS NOT NULL AND vMaster IS NOT NULL AND s."nCaseid" = vCase AND s."nOwnerid" = vMaster
             ELSE false
           END
       AND (vBatch IS NULL OR s."nUPid" = vBatch)
       AND (vDoc IS NULL OR s."nBundledetailid" = vDoc)
     ORDER BY s."nStoredid"
     LIMIT vSize OFFSET (vPage - 1) * vSize;
  RETURN ref;
END
$function$;

DO $c$
BEGIN
  IF (SELECT count(*) FROM pg_trigger t
       WHERE t.tgrelid = 'public."UploadStoredFile"'::regclass
         AND t.tgname IN ('trg_uploadstoredfile_no_change', 'trg_uploadstoredfile_no_truncate') AND t.tgenabled = 'O') <> 2 THEN
    RAISE EXCEPTION 'Check failed: the two append-only triggers of "UploadStoredFile" are not both in place and enabled.';
  END IF;
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%upload17%'
        AND p.proname IN ('et_upload_stored_add', 'et_upload_stored_list')) <> 2 THEN
    RAISE EXCEPTION 'Check failed: the 2 procedures of this script are not in place.';
  END IF;
END
$c$;

COMMIT;
