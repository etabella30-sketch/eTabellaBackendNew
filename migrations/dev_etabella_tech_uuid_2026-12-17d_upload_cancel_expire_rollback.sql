-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-17d_upload_cancel_expire.sql. DRAFT 2026-12-17, NOT APPLIED anywhere.
-- Needs the owner's yes like the migration itself.
--
-- Drops et_upload_mark_ended. After it the app can no longer mark upload files cancelled or expired.
-- Rows ALREADY marked X (cancelled) or E (expired) stay marked: putting them back to 'F' would overwrite data and would
-- make finished, cancelled uploads look unfinished (the cleaner has already removed their temporary parts). Each was
-- recorded in "UploadAudit" (cFrom 'F' -> cTo 'X' / 'E'), so a restore is possible later as its own approved step.
-- This script changes no row; it only reports how many rows carry the letters.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

DO $info$
DECLARE nX int; nE int;
BEGIN
  SELECT count(*) FILTER (WHERE "cStatus" = 'X'), count(*) FILTER (WHERE "cStatus" = 'E') INTO nX, nE FROM public."UploadDetail";
  RAISE NOTICE 'Upload rows marked cancelled (X): %, expired (E): %. They are left as they are.', nX, nE;
END
$info$;

BEGIN;

DROP FUNCTION IF EXISTS public.et_upload_mark_ended(json, refcursor);

COMMIT;
