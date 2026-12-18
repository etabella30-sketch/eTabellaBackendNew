-- =====================================================================================================================
-- DRAFT 2026-12-17. NOT APPLIED anywhere. Needs the owner's yes before it is applied on the isolated test copy, and
-- again before production (etabella_tech_uuid). Requires 2026-12-17a (audit log) and 2026-12-17c (load file).
-- Plan: qa-reports/upload-redesign-2026-12-17/PLAN.md sections 4.1, 5, 9 G9, decisions D2 and D5.
-- Plain-English guide: docs/upload-redesign-2026-12-17/DB-DRAFTS.md (change 4).
--
-- Upload file statuses "cancelled" and "expired", with NO change to any table.
--   How statuses are stored today: "UploadDetail"."cStatus" varchar(3), default 'F', no CHECK constraint. Letters in
--   use: F = not finished yet OR failed (every row starts with F), C = saved, V = saved but not verified, CF = saved,
--   conversion failed, OF = saved, OCR failed (set through et_upload_replacefile), P = old rows only. Read 2026-12-17
--   from the procedures and from the isolated copy (C 52,273 / F 5,552 / V 175 rows).
--   Smallest change: two NEW letters, written only by the new procedure below:
--     X = cancelled ("Cancel remaining upload": the file will not be sent or processed)
--     E = expired   (7 days with no part arriving: the cleaner removed its temporary parts)
--   The row stays (G9: marked, never deleted). Who / when / why goes to "UploadAudit".
--
-- NEW procedure (parameter json, ref refcursor):
--   et_upload_mark_ended   called by the upload app: cEnd 'cancelled' (a person: the batch's starter, a Case Admin of
--                          the case or a global admin; all active) or 'expired' (the cleaner only, no person).
--                          Marks ONLY the files it is given, ONLY if they belong to the batch, and ONLY if they are
--                          still 'F' (not finished). A file already saved (C, V, CF, OF) or already ended (X, E) is
--                          left exactly as it is and counted. It never touches a document ("BundleDetail"), a folder,
--                          "UploadMaster" or a file in storage. Writes one audit row per file marked and one for the
--                          batch, and ends the batch's open load file (status 'cancelled' / 'expired').
-- Guard: refuses to run if any "UploadDetail" row already uses X or E (the letters would mean two things).
--
-- Existing readers and the new letters (NOT changed by this script; listed in DB-DRAFTS.md for phase 2/3):
--   et_upload_report_detail_export prints X / E as "Pending"; et_upload_report_summary counts them in "failed"
--   (nTotal - nCompleted); the upload page's tracker ignores unknown letters (shows no news); et_upload_clearcompletes
--   deletes only C rows, so X / E rows are kept.
-- Nothing in this script changes or deletes an existing row. No existing table or procedure is changed.
-- Re-runnable. Refuses any database but etabella_tech_uuid and the test ones.
-- ROLLBACK: ..._rollback.sql (drops the procedure; rows already marked X / E stay marked, see there).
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
  IF to_regclass('public."UploadAudit"') IS NULL OR to_regclass('public."UploadLoadFile"') IS NULL
     OR (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%upload17%'
           AND p.proname IN ('et_upload17_jsonb', 'et_upload17_member', 'et_upload17_case_admin')) <> 3 THEN
    RAISE EXCEPTION 'Apply 2026-12-17a (audit log) and 2026-12-17c (load file) first.';
  END IF;
  IF EXISTS (SELECT 1 FROM public."UploadDetail" WHERE "cStatus" IN ('X', 'E')) THEN
    RAISE EXCEPTION 'Some upload rows already use the status X or E. Stop and choose other letters first.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
               AND p.proname = 'et_upload_mark_ended' AND p.prosrc NOT LIKE '%upload17%') THEN
    RAISE EXCEPTION 'A procedure et_upload_mark_ended exists and is not this migration''s. Stop and compare first.';
  END IF;
END
$pre$;

BEGIN;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_mark_ended
-- parameter: cEnd ('cancelled' | 'expired'), nCaseid, nUPid, nMasterid (required for 'cancelled', absent for
--   'expired'), cSource ('upload-page' | 'processes' for a person; 'cleaner' for an expiry), cReason (optional, 500),
--   jUDids: ["<nUDid>", ...] (1 to 20,000; the upload app names the files that are still outstanding).
-- Answer: msg 1, value, nMarked, nSaved (already saved, left alone), nAlready (already ended), nOther (another state,
--   left alone)  |  msg -1, value (nothing changed).
CREATE OR REPLACE FUNCTION public.et_upload_mark_ended(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: cancel / expire upload files (2026-12-17d)
  maxFiles constant int := 20000;
  vEnd text; vCase uuid; vBatch uuid; vUser uuid; vSource text; vReason text; jIds jsonb;
  vBatchCase uuid; vOwner uuid; vLetter text; nMarked int := 0; nSaved int := 0; nAlready int := 0; nOther int := 0;
  cRefusal text;
BEGIN
  BEGIN
    vEnd    := NULLIF(btrim(parameter ->> 'cEnd'), '');
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vBatch  := NULLIF(parameter ->> 'nUPid', '')::uuid;
    vUser   := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vSource := NULLIF(btrim(parameter ->> 'cSource'), '');
    vReason := left(NULLIF(btrim(parameter ->> 'cReason'), ''), 500);
    jIds    := et_upload17_jsonb(parameter -> 'jUDids');
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vEnd IS NULL OR vEnd NOT IN ('cancelled', 'expired') OR vCase IS NULL OR vBatch IS NULL
                           OR jIds IS NULL OR jsonb_typeof(jIds) <> 'array') THEN
    cRefusal := 'The request is not valid.';
  END IF;
  IF cRefusal IS NULL AND (jsonb_array_length(jIds) < 1 OR jsonb_array_length(jIds) > maxFiles) THEN
    cRefusal := format('Send between 1 and %s files at a time.', maxFiles);
  END IF;
  IF cRefusal IS NULL AND vEnd = 'expired' AND (vUser IS NOT NULL OR vSource IS DISTINCT FROM 'cleaner') THEN
    cRefusal := 'An upload expires by the cleaner only.';
  END IF;
  IF cRefusal IS NULL AND vEnd = 'cancelled' AND (vUser IS NULL OR vSource IS NULL OR vSource NOT IN ('upload-page', 'processes')) THEN
    cRefusal := 'A person is required to cancel an upload.';
  END IF;
  IF cRefusal IS NULL THEN
    SELECT um."nCaseid", um."nUserid" INTO vBatchCase, vOwner FROM "UploadMaster" um WHERE um."nUPid" = vBatch;
    IF vBatchCase IS DISTINCT FROM vCase THEN
      cRefusal := 'This upload is not in this case.';
    END IF;
  END IF;
  IF cRefusal IS NULL AND vEnd = 'cancelled'
     AND NOT ((vUser = vOwner AND et_upload17_member(vUser, vCase)) OR et_upload17_case_admin(vUser, vCase)) THEN
    cRefusal := 'Only the person who started this upload, a Case Admin or an administrator can cancel it.';
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _ume17 (udid uuid) ON COMMIT DROP;
  TRUNCATE _ume17;  -- this session's own temp table of this call, never a real table
  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _ume17 SELECT DISTINCT (x.e #>> '{}')::uuid FROM jsonb_array_elements(jIds) AS x(e);
    EXCEPTION WHEN others THEN
      cRefusal := 'An upload file id of the list is not valid.';
    END;
  END IF;
  IF cRefusal IS NULL AND EXISTS (SELECT 1 FROM _ume17 i WHERE i.udid IS NULL OR NOT EXISTS (
       SELECT 1 FROM "UploadDetail" ud WHERE ud."nUDid" = i.udid AND ud."nUPid" = vBatch)) THEN
    cRefusal := 'Some files are not in this upload. Nothing was changed.';
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  vLetter := CASE vEnd WHEN 'cancelled' THEN 'X' ELSE 'E' END;
  -- Lock the batch's rows being decided, so a file that is saved at this very moment is either saved or ended, never both.
  PERFORM 1 FROM "UploadDetail" ud WHERE ud."nUDid" IN (SELECT i.udid FROM _ume17 i) FOR UPDATE;
  SELECT count(*) FILTER (WHERE ud."cStatus" IN ('C', 'V', 'CF', 'OF')),
         count(*) FILTER (WHERE ud."cStatus" IN ('X', 'E')),
         count(*) FILTER (WHERE ud."cStatus" IS NULL OR ud."cStatus" NOT IN ('F', 'C', 'V', 'CF', 'OF', 'X', 'E'))
    INTO nSaved, nAlready, nOther
    FROM "UploadDetail" ud JOIN _ume17 i ON i.udid = ud."nUDid";

  WITH marked AS (
    UPDATE "UploadDetail" ud SET "cStatus" = vLetter
      FROM _ume17 i
     WHERE ud."nUDid" = i.udid AND ud."nUPid" = vBatch AND ud."cStatus" = 'F'
    RETURNING ud."nUDid", ud."cName", ud."nBundledetailid"
  )
  INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nUDid", "nBundledetailid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
  SELECT vCase, vBatch, m."nUDid", m."nBundledetailid", vUser, vOwner, vSource, vEnd,
         jsonb_strip_nulls(jsonb_build_object('cName', m."cName", 'cReason', vReason, 'cFrom', 'F', 'cTo', vLetter))
    FROM marked m;
  GET DIAGNOSTICS nMarked = ROW_COUNT;

  UPDATE "UploadLoadFile" SET "cStatus" = vEnd, "dUpdateDt" = clock_timestamp(), "dEndDt" = clock_timestamp()
   WHERE "nUPid" = vBatch AND "cStatus" IN ('received', 'checked', 'review', 'confirmed', 'applying');

  INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
  VALUES (vCase, vBatch, vUser, vOwner, vSource, vEnd,
          jsonb_strip_nulls(jsonb_build_object('scope', 'batch', 'cReason', vReason, 'nNamed', (SELECT count(*) FROM _ume17),
                                               'nMarked', nMarked, 'nSaved', nSaved, 'nAlready', nAlready, 'nOther', nOther)));

  OPEN ref FOR
    SELECT 1 AS msg,
           format('%s file(s) marked %s. %s already saved and %s already ended were left as they are.',
                  nMarked, vEnd, nSaved, nAlready) AS value,
           nMarked AS "nMarked", nSaved AS "nSaved", nAlready AS "nAlready", nOther AS "nOther";
  RETURN ref;
END
$function$;

DO $c$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                   AND p.proname = 'et_upload_mark_ended' AND p.prosrc LIKE '%upload17%') THEN
    RAISE EXCEPTION 'Check failed: et_upload_mark_ended is not in place.';
  END IF;
END
$c$;

COMMIT;
