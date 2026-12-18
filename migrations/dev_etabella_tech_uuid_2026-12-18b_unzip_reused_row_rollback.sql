-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-18b_unzip_reused_row.sql. DRAFT 2026-12-18, NOT APPLIED anywhere. Needs the
-- owner's yes like the migration itself.
-- Puts back et_upload_unzip exactly as it was before 18b: the body read from the isolated copy on 2026-12-18
-- (pg_get_functiondef), the same as production's (md5 of prosrc with CR removed d5eb9358f6e90cfb61cfa56cde0b3790).
-- Brings the old behaviour back: a reused JobMaster row keeps the earlier upload's settings, and nCompleted gets +1 on
-- every call. Changes no table and no row; rows written while 18b was in place keep their values.
-- Guard: only on etabella_tech_uuid / etabella_rg / etabella, and only when the body in place is 18b's
-- (fba41e8673d79f33a8aff35fb17fa688) or already the old one (re-run). Checks the old md5 afterwards.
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
  IF m IS NULL OR m NOT IN ('fba41e8673d79f33a8aff35fb17fa688', 'd5eb9358f6e90cfb61cfa56cde0b3790') THEN
    RAISE EXCEPTION 'et_upload_unzip is neither 18b''s body nor the old one (md5 %); nothing changed.', m;
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.et_upload_unzip(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid;nCaseid uuid;nSectionid uuid;nBundleid uuid;cPath text;nJobid uuid;identifier text;nUDid uuid;
converttype text;bIsconvert boolean;nUPid uuid;bIsocr boolean;nOcrtype int;

BEGIN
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

    update "JobMaster" set "cStatus" = 'P',"nUDid"=nUDid where "nJobid" = nJobid;

else

insert into "JobMaster"("cPath","nUserid","nCaseid","dCreatedt","nBundleid","nSectionid","identifier","nUDid","converttype","bIsconvert","bIsocr","nOcrtype")
values(cPath,nMasterid,nCaseid,now(),nBundleid,nSectionid,identifier,nUDid,converttype,bIsconvert,bIsocr,nOcrtype)
returning "nJobid" into nJobid;

end if;

update "UploadDetail" set "isUploaded" = true,"cStatus" = 'C' where "nUDid" = nUDid;

select "nUPid" into nUPid from "UploadDetail" where "nUDid" = nUDid;
update "UploadMaster" set "nCompleted" = coalesce("nCompleted") + 1 where "nUPid" = nUPid;

open ref for select 1 as msg,'Updated' as value,nJobid as "nJobid";

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

DO $check$
DECLARE m text;
BEGIN
  SELECT md5(replace(p.prosrc, chr(13), '')) INTO m FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_unzip';
  IF m IS DISTINCT FROM 'd5eb9358f6e90cfb61cfa56cde0b3790' THEN
    RAISE EXCEPTION 'et_upload_unzip after the rollback has md5 %, expected d5eb9358f6e90cfb61cfa56cde0b3790; rolled back, nothing changed.', m;
  END IF;
END
$check$;

COMMIT;
