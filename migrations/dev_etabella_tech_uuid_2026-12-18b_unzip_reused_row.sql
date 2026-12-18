-- =====================================================================================================================
-- 2026-12-18b (upload18b). ZIP unpacking job row: a reused row takes THIS upload's settings; a file is counted once.
-- DRAFT 2026-12-18, NOT APPLIED anywhere. Needs the owner's yes before it is applied on the isolated test copy, and again
-- before production (etabella_tech_uuid). Replaces ONE procedure (et_upload_unzip, same signature), changes no table
-- and no row, and no other procedure.
-- Rollback: dev_etabella_tech_uuid_2026-12-18b_unzip_reused_row_rollback.sql (the body before, md5 d5eb9358...).
-- Check:    dev_etabella_tech_uuid_2026-12-18b_unzip_reused_row_check_readonly.sql (READ ONLY: which body is in place).
-- Test:     dev_etabella_tech_uuid_2026-12-18b_unzip_reused_row_test.sql (isolated copy only, one transaction, ROLLBACK).
--
-- What was wrong in et_upload_unzip (production and isolated copy, identical on 2026-12-18: md5 of prosrc with CR
-- removed d5eb9358f6e90cfb61cfa56cde0b3790). The upload server calls it once per ZIP when the ZIP has been put together
-- (MergeProcessor -> UpdatefileinfoService.jobStart); the unpacking (UnzipProcessor) then reads the row back through
-- et_upload_getjobdetail.
--   1. It looks for a "JobMaster" row with the same "cPath" in the case. When one exists it set only "cStatus" 'P' and
--      "nUDid". The row kept the settings of the upload that made it: OCR on/off, OCR type, conversion (converttype,
--      bIsconvert), section, folder, identifier and user. The ZIP's documents were then filed with the EARLIER upload's
--      section, folder, conversion and OCR (moveto-s3.service: bIsocr && converttype != 'B'), and the resume identity
--      check (validateZipExtraction: user, section, folder, identifier) did not match this upload. Since 61e19f78d the
--      server takes OCR on/off from the unpacking job (owner D5); that override stays, nothing else was covered.
--   2. (Low) "UploadMaster"."nCompleted" got +1 on EVERY call, so a call repeated for the same upload file (the merge
--      run again) counted that file twice in its batch.
-- Now:
--   - A reused row also takes this call's "nUserid", "nSectionid", "nBundleid", "identifier", "converttype",
--     "bIsconvert", "bIsocr" and "nOcrtype": exactly the values a new row is inserted with (an option left out of the
--     call gives what the insert gives: bIsocr / bIsconvert false, the others NULL). "cStatus" 'P' and "nUDid" as
--     before. "cPath" and "nCaseid" (the keys it was found by) and "dCreatedt" stay.
--   - nCompleted gets +1 when this call INSERTS the row (exactly as before), or when this call's upload file
--     ("UploadDetail" nUDid) was not yet saved (not already "isUploaded" true with "cStatus" 'C'), and not otherwise.
--     nCompleted counts the saved files of a batch, and this procedure is what marks a ZIP's upload file saved, so the
--     file is counted by the call that saves it. Keyed on the upload file, not on the JobMaster row's status, because:
--       a repeated call for the same file finds it already saved -> +0, whether its unpacking is still running ('P'),
--         finished ('C') or failed ('F');
--       a DIFFERENT upload (another file of another batch) that lands on the same path is counted once in ITS batch,
--         even when the old row is still 'P' (an unpacking that never finished) -> +1.
--     The file's row is read FOR UPDATE, so two calls for one file at the same moment count it once.
--   - A new row: unchanged (same insert, same +1, same answer). The answer is unchanged in every case.
-- The server needs no change: it sends every one of these values already (merge.processor.ts jobObj) and keeps taking
-- OCR on/off from the job (resume and retry keep the selection they started with, owner D5).
-- Guard: refuses any database but etabella_tech_uuid / etabella_rg / etabella, and refuses unless the body in place is
-- the one this was written against (md5 of prosrc with CR removed d5eb9358f6e90cfb61cfa56cde0b3790) or this script's
-- own (re-run: replaces it with the same text). After the change it checks that the new body's md5 is the expected one.
-- Run (as the procedure's owner):  psql -v ON_ERROR_STOP=1 -d <db> -f this file
-- =====================================================================================================================
\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE m text;
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  SELECT md5(replace(p.prosrc, chr(13), '')) INTO m FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_unzip'
     AND pg_get_function_identity_arguments(p.oid) = 'parameter json, ref refcursor';
  IF m IS NULL OR m NOT IN ('d5eb9358f6e90cfb61cfa56cde0b3790', 'fba41e8673d79f33a8aff35fb17fa688') THEN
    RAISE EXCEPTION 'et_upload_unzip is not the body this script was written against (md5 %); nothing changed.', m;
  END IF;
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_unzip') <> 1 THEN
    RAISE EXCEPTION 'More than one et_upload_unzip exists; stop and compare first. Nothing changed.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.et_upload_unzip(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
<<v>>
declare nMasterid uuid;nCaseid uuid;nSectionid uuid;nBundleid uuid;cPath text;nJobid uuid;identifier text;nUDid uuid;
converttype text;bIsconvert boolean;nUPid uuid;bIsocr boolean;nOcrtype int;
bNewrow boolean := false;bSaved boolean := false;

BEGIN
-- upload18b: a reused JobMaster row takes this call's settings; nCompleted counts an upload file once.
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
cPath := parameter ->>'cPath';
nSectionid := NULLIF(parameter ->>'nSectionid','')::uuid;
nBundleid := NULLIF(parameter ->>'nBundleid','')::uuid;
identifier := parameter ->>'identifier';
nUDid := NULLIF(parameter ->>'nUDid','')::uuid;
converttype := parameter ->>'converttype';
bIsconvert := coalesce((parameter ->>'bIsconvert'),'false')::boolean;
nOcrtype := parameter ->>'nOcrtype';
bIsocr := coalesce((parameter ->>'bIsocr'),'false')::boolean;

nJobid = (select "nJobid" from "JobMaster" where "cPath" = cPath and "nCaseid" = nCaseid limit 1);

if(nJobid IS NOT NULL)then

    -- upload18b: the row an earlier upload of this path made takes this call's settings, the values the insert below
    -- uses. cPath, nCaseid and dCreatedt stay. v. = this block's variable ("identifier", "converttype" are columns too).
    update "JobMaster" set "cStatus" = 'P',"nUDid"=nUDid,"nUserid"=v.nMasterid,"nSectionid"=v.nSectionid,
        "nBundleid"=v.nBundleid,"identifier"=v.identifier,"converttype"=v.converttype,"bIsconvert"=v.bIsconvert,
        "bIsocr"=v.bIsocr,"nOcrtype"=v.nOcrtype
    where "nJobid" = nJobid;

else

insert into "JobMaster"("cPath","nUserid","nCaseid","dCreatedt","nBundleid","nSectionid","identifier","nUDid","converttype","bIsconvert","bIsocr","nOcrtype")
values(cPath,nMasterid,nCaseid,now(),nBundleid,nSectionid,identifier,nUDid,converttype,bIsconvert,bIsocr,nOcrtype)
returning "nJobid" into nJobid;
bNewrow := true;

end if;

-- upload18b: the upload file is counted once: a repeated call for a file already saved adds nothing.
select "nUPid",("isUploaded" IS TRUE AND "cStatus" = 'C') into nUPid,bSaved from "UploadDetail" where "nUDid" = nUDid for update;

update "UploadDetail" set "isUploaded" = true,"cStatus" = 'C' where "nUDid" = nUDid;

if(bNewrow OR NOT coalesce(bSaved,false))then
update "UploadMaster" set "nCompleted" = coalesce("nCompleted") + 1 where "nUPid" = nUPid;
end if;

open ref for select 1 as msg,'Updated' as value,nJobid as "nJobid";

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

DO $check$
DECLARE m text;
BEGIN
  SELECT md5(replace(p.prosrc, chr(13), '')) INTO m FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_unzip';
  IF m IS DISTINCT FROM 'fba41e8673d79f33a8aff35fb17fa688' THEN
    RAISE EXCEPTION 'et_upload_unzip after the change has md5 %, expected fba41e8673d79f33a8aff35fb17fa688; rolled back, nothing changed.', m;
  END IF;
END
$check$;

COMMIT;
