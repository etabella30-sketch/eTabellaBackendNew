-- =====================================================================================================================
-- DRAFT 2026-12-18. NOT APPLIED anywhere. Needs the owner's yes before it is applied on the isolated test copy, and
-- again before production (etabella_tech_uuid). Requires 2026-12-17a (audit log, helpers) and 2026-12-17c (load files).
-- Owner decision D1 (2026-12-18): keep the ORIGINAL load file (the Excel / CSV a person gives an upload) for audit and
-- troubleshooting. Never deleted by the app.
--
-- The file itself goes to the bucket, put there by the upload app (never by this script), at
--   cases/<nCaseid>/uploads/<nUPid>/load-file/<random uuid>.<xlsx|csv>
-- The database keeps, per original:
--   "UploadLoadFileOriginal"  its original name, type, bucket key, size, SHA-256, who gave it and when, the load file
--                             (UploadLoadFile, 17c) it is the original of (same batch, SHA-256, size and type), and
--                             whether the object is in the bucket yet ('pending', then 'stored', once).
--   One original per batch and content: the same file sent again (a retry) finds its row and its key, so the app never
--   makes a second object for it.
-- Guards (triggers): no row can be deleted or truncated; the identity columns (name, type, key, size, SHA-256, case,
--   batch, load file, uploader, time) never change; a row changes once, from 'pending' to 'stored', and never again.
--
-- NEW procedures (parameter json, ref refcursor), called by the upload app only:
--   et_upload_loadfile_original_add     the person who started the batch, an active member of its case; a load file
--                                       of the batch with the same SHA-256, size and type must exist. A new row
--                                       'pending' with the key the app proposes, or the row this batch already has for
--                                       this SHA-256 (with ITS key: the app then puts nothing new).
--   et_upload_loadfile_original_stored  the object is in the bucket with the original's size: 'stored'
--                                                                                     -> audit 'loadfile_original_stored'
--   et_upload_loadfile_original_list    the stored originals of a batch, for a Case Admin of the case or a Super Admin
--                                       (et_upload17_case_admin). Never the bucket key.
--   et_upload_loadfile_original_open    one stored original (the newest when none is named) with its key, for a Case
--                                       Admin of the case or a Super Admin; the app streams it -> audit 'loadfile_original_downloaded'
-- The audit rows never carry the bucket key: the bucket answers anyone who knows a key (owner 2026-12-18: bucket and
-- policy unchanged), so the key is given to the upload app only.
-- No foreign key to "UploadMaster" (existing deletes, see 2026-12-17a): the original stays readable after "Clear
-- completed". One foreign key, to "UploadLoadFile" (17c), whose rows can never be deleted.
-- Nothing in this script changes or deletes an existing row. No existing table or procedure is changed.
-- Re-runnable. Refuses any database but etabella_tech_uuid and the test ones.
-- ROLLBACK: ..._rollback.sql (drops the four procedures; the table, its rows and its guards are KEPT).
-- CHECK (read-only): ..._check_readonly.sql.   TEST (isolated copy, one transaction, ROLLBACK): ..._test.sql.
-- Note: these procedures call the 17a helpers, so their source contains "upload17": roll 18a back before 17c / 17a.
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
  IF to_regclass('public."UploadAudit"') IS NULL OR to_regclass('public."UploadLoadFile"') IS NULL
     OR (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%upload17%'
           AND p.proname IN ('fn_upload_append_only', 'fn_upload_keep_columns', 'et_upload17_jsonb', 'et_upload17_member',
                             'et_upload17_case_admin')) <> 5 THEN
    RAISE EXCEPTION 'Apply 2026-12-17a (audit log) and 2026-12-17c (load files) first.';
  END IF;
  IF to_regclass('public."UploadLoadFileOriginal"') IS NOT NULL
     AND obj_description(to_regclass('public."UploadLoadFileOriginal"'), 'pg_class')
         IS DISTINCT FROM 'upload18a: original load file of an upload batch (D1), kept' THEN
    RAISE EXCEPTION 'A table "UploadLoadFileOriginal" exists and is not this migration''s. Stop and compare first.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
               AND p.proname IN ('fn_upload_original_stored_once', 'et_upload_loadfile_original_add',
                                 'et_upload_loadfile_original_stored', 'et_upload_loadfile_original_list',
                                 'et_upload_loadfile_original_open')
               AND p.prosrc NOT LIKE '%upload18a%') THEN
    RAISE EXCEPTION 'A procedure with one of this script''s names exists and is not this migration''s. Stop and compare first.';
  END IF;
END
$pre$;

BEGIN;

-- ---------------------------------------------------------------------------------------------------------------------
-- Table
CREATE TABLE IF NOT EXISTS public."UploadLoadFileOriginal" (
  "nOriginalid"  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid"      uuid NOT NULL,
  "nUPid"        uuid NOT NULL,                             -- the batch (UploadMaster."nUPid"; no foreign key, see 17a)
  "nLoadfileid"  uuid NOT NULL REFERENCES public."UploadLoadFile" ("nLoadfileid"),   -- the load file it is the original of
  "cName"        varchar(260) NOT NULL,                     -- the file name as the person had it
  "cType"        varchar(4) NOT NULL CHECK ("cType" IN ('xlsx', 'csv')),
  "cKey"         varchar(500) NOT NULL,                     -- bucket key: cases/<nCaseid>/uploads/<nUPid>/load-file/<uuid>.<cType>
  "nBytes"       bigint NOT NULL CHECK ("nBytes" BETWEEN 1 AND 26214400),             -- 25 MB at most
  "cSha256"      char(64) NOT NULL CHECK ("cSha256" ~ '^[0-9a-f]{64}$'),
  "nUploaderid"  uuid NOT NULL,                             -- who gave it (the person who started the batch)
  "cStatus"      varchar(7) NOT NULL DEFAULT 'pending' CHECK ("cStatus" IN ('pending', 'stored')),
  "cVersion"     varchar(200),                              -- the bucket's version id or ETag of the object, when given
  "dCreateDt"    timestamptz NOT NULL DEFAULT clock_timestamp(),
  "dStoredDt"    timestamptz,
  CONSTRAINT "UploadLoadFileOriginal_key" UNIQUE ("cKey"),
  CONSTRAINT "UploadLoadFileOriginal_batch_content" UNIQUE ("nUPid", "cSha256"),
  CONSTRAINT "UploadLoadFileOriginal_key_form" CHECK ("cKey" ~ ('^cases/' || "nCaseid"::text || '/uploads/' || "nUPid"::text
    || '/load-file/[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.' || "cType" || '$')),
  CONSTRAINT "UploadLoadFileOriginal_name" CHECK ("cName" !~ '[/\\]' AND "cName" !~ '[[:cntrl:]]'
    AND lower("cName") LIKE ('%.' || "cType")),
  CONSTRAINT "UploadLoadFileOriginal_stored" CHECK (("cStatus" = 'stored') = ("dStoredDt" IS NOT NULL))
);
COMMENT ON TABLE public."UploadLoadFileOriginal" IS 'upload18a: original load file of an upload batch (D1), kept';
CREATE INDEX IF NOT EXISTS "UploadLoadFileOriginal_case" ON public."UploadLoadFileOriginal" ("nCaseid", "dCreateDt" DESC);
CREATE INDEX IF NOT EXISTS "UploadLoadFileOriginal_loadfile" ON public."UploadLoadFileOriginal" ("nLoadfileid");

-- ---------------------------------------------------------------------------------------------------------------------
-- Guards
CREATE OR REPLACE FUNCTION public.fn_upload_original_stored_once()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
  -- upload18a: an original load file row changes once, from 'pending' to 'stored', and never again (2026-12-18a).
  IF OLD."cStatus" = 'stored' OR NEW."cStatus" IS DISTINCT FROM 'stored' THEN
    RAISE EXCEPTION USING ERRCODE = 'insufficient_privilege',
      MESSAGE = format('%s: a row changes once, from pending to stored, and never again.', TG_TABLE_NAME);
  END IF;
  RETURN NEW;
END
$function$;

DO $t$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFileOriginal"'::regclass AND tgname = 'trg_uploadloadfileoriginal_keep') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfileoriginal_keep BEFORE UPDATE OR DELETE ON public."UploadLoadFileOriginal"
      FOR EACH ROW EXECUTE FUNCTION public.fn_upload_keep_columns('nOriginalid', 'nCaseid', 'nUPid', 'nLoadfileid', 'cName',
        'cType', 'cKey', 'nBytes', 'cSha256', 'nUploaderid', 'dCreateDt')$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFileOriginal"'::regclass AND tgname = 'trg_uploadloadfileoriginal_once') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfileoriginal_once BEFORE UPDATE ON public."UploadLoadFileOriginal"
      FOR EACH ROW EXECUTE FUNCTION public.fn_upload_original_stored_once()$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadLoadFileOriginal"'::regclass AND tgname = 'trg_uploadloadfileoriginal_no_truncate') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadloadfileoriginal_no_truncate BEFORE TRUNCATE ON public."UploadLoadFileOriginal"
      FOR EACH STATEMENT EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
END
$t$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_original_add
-- parameter: nMasterid (the uploader), nCaseid, nUPid, cName, cType ('xlsx' | 'csv'), nBytes, cSha256 (lowercase hex),
--   cKey (the key the app proposes: cases/<nCaseid>/uploads/<nUPid>/load-file/<random uuid v4>.<cType>).
-- Answer: msg 1, nOriginalid, nLoadfileid, cKey (the key to use: the proposed one for a new row, else the row's own),
--   cStatus ('pending' | 'stored'), bNew  |  msg -1, value = the reason (nothing written).
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_original_add(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload18a: original load file add (2026-12-18a)
  maxBytes constant bigint := 26214400;   -- 25 MB
  uuidRe constant text := '[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';
  vUser uuid; vCase uuid; vBatch uuid; vName text; vType text; vKey text; vBytes bigint; vSha text;
  vBatchCase uuid; vOwner uuid; vLoadfile uuid; o record; cRefusal text;
BEGIN
  BEGIN
    vUser  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vCase  := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vBatch := NULLIF(parameter ->> 'nUPid', '')::uuid;
    vName  := NULLIF(btrim(parameter ->> 'cName'), '');
    vType  := lower(NULLIF(btrim(parameter ->> 'cType'), ''));
    vKey   := NULLIF(btrim(parameter ->> 'cKey'), '');
    vBytes := NULLIF(parameter ->> 'nBytes', '')::bigint;
    vSha   := lower(NULLIF(btrim(parameter ->> 'cSha256'), ''));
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
    SELECT um."nCaseid", um."nUserid" INTO vBatchCase, vOwner FROM "UploadMaster" um WHERE um."nUPid" = vBatch;
    IF vBatchCase IS DISTINCT FROM vCase THEN
      cRefusal := 'This upload is not in this case.';
    ELSIF vOwner IS DISTINCT FROM vUser THEN
      cRefusal := 'Only the person who started this upload can give its original load file.';
    END IF;
  END IF;
  IF cRefusal IS NULL THEN
    cRefusal := CASE
      WHEN vType IS NULL OR vType NOT IN ('xlsx', 'csv') THEN 'An original load file must be .xlsx or .csv.'
      WHEN vName IS NULL OR length(vName) > 260 OR vName ~ '[/\\]' OR vName ~ '[[:cntrl:]]'
        THEN 'The load file name is missing, too long or not valid.'
      WHEN lower(vName) NOT LIKE ('%.' || vType) THEN 'The load file name does not end in .' || vType || '.'
      WHEN vBytes IS NULL OR vBytes < 1 OR vBytes > maxBytes THEN 'The original load file is empty or larger than 25 MB.'
      WHEN vSha IS NULL OR vSha !~ '^[0-9a-f]{64}$' THEN 'The SHA-256 must be 64 hexadecimal characters.'
      WHEN vKey IS NULL OR length(vKey) > 500
           OR vKey !~ ('^cases/' || vCase::text || '/uploads/' || vBatch::text || '/load-file/' || uuidRe || '\.' || vType || '$')
        THEN 'The storage key of the original load file is not valid.'
    END;
  END IF;
  IF cRefusal IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('upload18a-original:' || vBatch::text));
    SELECT x.* INTO o FROM "UploadLoadFileOriginal" x WHERE x."nUPid" = vBatch AND x."cSha256" = vSha;
    IF FOUND THEN
      IF o."nBytes" <> vBytes OR o."cType" <> vType THEN
        cRefusal := 'An original with this SHA-256 but another size or type is already kept for this upload.';
      ELSE
        -- the same file again (a retry): its row and its own key; nothing new is written
        OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, o."nOriginalid" AS "nOriginalid", o."nLoadfileid" AS "nLoadfileid",
          o."cKey"::text AS "cKey", o."cStatus"::text AS "cStatus", false AS "bNew";
        RETURN ref;
      END IF;
    END IF;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT l."nLoadfileid" INTO vLoadfile FROM "UploadLoadFile" l
     WHERE l."nUPid" = vBatch AND l."cSha256" = vSha AND l."nBytes" = vBytes AND l."cType" = vType
     ORDER BY l."nVersion" DESC LIMIT 1;
    IF vLoadfile IS NULL THEN
      cRefusal := 'No load file of this upload has this content: the load file must be sent first.';
    ELSIF EXISTS (SELECT 1 FROM "UploadLoadFileOriginal" x WHERE x."cKey" = vKey) THEN
      cRefusal := 'This storage key is already used.';
    END IF;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  INSERT INTO "UploadLoadFileOriginal" ("nCaseid", "nUPid", "nLoadfileid", "cName", "cType", "cKey", "nBytes", "cSha256",
                                        "nUploaderid")
  VALUES (vCase, vBatch, vLoadfile, vName, vType, vKey, vBytes, vSha, vUser)
  RETURNING * INTO o;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, o."nOriginalid" AS "nOriginalid", o."nLoadfileid" AS "nLoadfileid",
    o."cKey"::text AS "cKey", o."cStatus"::text AS "cStatus", true AS "bNew";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_original_stored
-- parameter: nMasterid (the uploader), nOriginalid, nBytes (the size the bucket reports for the object), cVersion
--   (optional: the bucket's version id or ETag).
-- Answer: msg 1, bAlready (it was 'stored' already: nothing changed)  |  msg -1, value.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_original_stored(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload18a: original load file stored (2026-12-18a)
  vUser uuid; vId uuid; vBytes bigint; vVer text; o record; cRefusal text;
BEGIN
  BEGIN
    vUser  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId    := NULLIF(parameter ->> 'nOriginalid', '')::uuid;
    vBytes := NULLIF(parameter ->> 'nBytes', '')::bigint;
    vVer   := NULLIF(btrim(parameter ->> 'cVersion'), '');
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vUser IS NULL OR vId IS NULL OR vBytes IS NULL) THEN
    cRefusal := 'The request is not valid.';
  END IF;
  IF cRefusal IS NULL AND length(vVer) > 200 THEN
    cRefusal := 'The storage version is too long.';
  END IF;
  IF cRefusal IS NULL THEN
    SELECT x.* INTO o FROM "UploadLoadFileOriginal" x WHERE x."nOriginalid" = vId FOR UPDATE;
    IF NOT FOUND THEN
      cRefusal := 'Original load file not found.';
    ELSIF o."nUploaderid" IS DISTINCT FROM vUser THEN
      cRefusal := 'Only the person who started this upload can give its original load file.';
    ELSIF NOT et_upload17_member(vUser, o."nCaseid") THEN
      cRefusal := 'Case access required.';
    ELSIF o."nBytes" <> vBytes THEN
      cRefusal := 'The stored object does not have the size of the original load file.';
    END IF;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;
  IF o."cStatus" = 'stored' THEN
    OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, true AS "bAlready";
    RETURN ref;
  END IF;

  UPDATE "UploadLoadFileOriginal" SET "cStatus" = 'stored', "dStoredDt" = clock_timestamp(), "cVersion" = vVer
   WHERE "nOriginalid" = vId;
  INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
  VALUES (o."nCaseid", o."nUPid", vUser, o."nUploaderid", 'upload-page', 'loadfile_original_stored',
          jsonb_build_object('nOriginalid', o."nOriginalid", 'nLoadfileid', o."nLoadfileid", 'cName', o."cName",
                             'cType', o."cType", 'nBytes', o."nBytes", 'cSha256', o."cSha256"::text));
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, false AS "bAlready";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_original_list
-- parameter: nMasterid, nCaseid, nUPid. Only a Case Admin of the case or a Super Admin (et_upload17_case_admin).
-- Answer: one row per STORED original of the batch, newest first: msg 1, nOriginalid, nLoadfileid, nVersion (of the
--   load file), cName, cType, nBytes, cSha256, nUploaderid, dStoredDt. Never the key. None: no row.  |  msg -1, value.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_original_list(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload18a: original load file list (2026-12-18a)
  vUser uuid; vCase uuid; vBatch uuid; cRefusal text;
BEGIN
  BEGIN
    vUser  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vCase  := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vBatch := NULLIF(parameter ->> 'nUPid', '')::uuid;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vUser IS NULL OR vCase IS NULL OR vBatch IS NULL) THEN
    cRefusal := 'The case, the upload or the user is missing.';
  END IF;
  IF cRefusal IS NULL AND NOT et_upload17_case_admin(vUser, vCase) THEN
    cRefusal := 'Only a Case Admin of this case or a Super Admin can see the original load file.';
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, 'OK' AS value, x."nOriginalid", x."nLoadfileid", l."nVersion", x."cName"::text AS "cName",
           x."cType"::text AS "cType", x."nBytes", x."cSha256"::text AS "cSha256", x."nUploaderid", x."dStoredDt"
      FROM "UploadLoadFileOriginal" x
      LEFT JOIN "UploadLoadFile" l ON l."nLoadfileid" = x."nLoadfileid"
     WHERE x."nCaseid" = vCase AND x."nUPid" = vBatch AND x."cStatus" = 'stored'
     ORDER BY x."dStoredDt" DESC, x."nOriginalid";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_loadfile_original_open
-- parameter: nMasterid, nCaseid, nUPid, nOriginalid (optional: else the newest stored original of the batch).
--   Only a Case Admin of the case or a Super Admin. Records who asked (audit 'loadfile_original_downloaded', source
--   'processes', without the key).
-- Answer: msg 1, nOriginalid, cKey, cName, cType, nBytes, cSha256  |  msg -1, value.
CREATE OR REPLACE FUNCTION public.et_upload_loadfile_original_open(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload18a: original load file open (2026-12-18a)
  vUser uuid; vCase uuid; vBatch uuid; vId uuid; o record; cRefusal text;
BEGIN
  BEGIN
    vUser  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vCase  := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vBatch := NULLIF(parameter ->> 'nUPid', '')::uuid;
    vId    := NULLIF(parameter ->> 'nOriginalid', '')::uuid;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vUser IS NULL OR vCase IS NULL OR vBatch IS NULL) THEN
    cRefusal := 'The case, the upload or the user is missing.';
  END IF;
  IF cRefusal IS NULL AND NOT et_upload17_case_admin(vUser, vCase) THEN
    cRefusal := 'Only a Case Admin of this case or a Super Admin can download the original load file.';
  END IF;
  IF cRefusal IS NULL THEN
    SELECT x.* INTO o FROM "UploadLoadFileOriginal" x
     WHERE x."nCaseid" = vCase AND x."nUPid" = vBatch AND x."cStatus" = 'stored' AND (vId IS NULL OR x."nOriginalid" = vId)
     ORDER BY x."dStoredDt" DESC, x."nOriginalid" LIMIT 1;
    IF NOT FOUND THEN
      cRefusal := 'Original load file not found.';
    END IF;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
  VALUES (o."nCaseid", o."nUPid", vUser, o."nUploaderid", 'processes', 'loadfile_original_downloaded',
          jsonb_build_object('nOriginalid', o."nOriginalid", 'nLoadfileid', o."nLoadfileid", 'cName', o."cName",
                             'nBytes', o."nBytes", 'cSha256', o."cSha256"::text));
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, o."nOriginalid" AS "nOriginalid", o."cKey"::text AS "cKey",
    o."cName"::text AS "cName", o."cType"::text AS "cType", o."nBytes" AS "nBytes", o."cSha256"::text AS "cSha256";
  RETURN ref;
END
$function$;

COMMIT;
