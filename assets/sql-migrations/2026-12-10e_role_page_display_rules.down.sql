-- 2026-12-10e_role_page_display_rules.down.sql
--
-- Rollback of 2026-12-10e_role_page_display_rules.up.sql: drops the six display columns of "PermissionCatalogue"
-- ("cShowHeading", "cShowGroup", "nShowOrder", "bShowGlobal", "bShowCase", "cCaseLabel") and the index
-- "PermissionCatalogue_nShowOrder_key", and puts et_pm_catalogue back as 2026-12-09c wrote it (seven columns).
--
-- Effect: the catalogue is 2026-12-10d's 186 rows again (hash 548bdc59a601967d9e373c0bc09d0871). The front end that reads
-- the display columns then falls back to its own copy of the lists (the pages look the same). No role value is touched.
--
-- Safety
--   * One transaction; lock_timeout 5s; etabella_tech_uuid only (or the database named by etabella.expected_database).
--   * Runs only when the six columns hold exactly the up script's values (catalogue hash d3c932383d749688a889584361494dd6)
--     and et_pm_catalogue is the up script's (bf0f7806a4154296b7641152e6c6926e): a later change of a display value would be
--     lost by dropping the columns, so it refuses then ("Drift") and changes nothing. Already rolled back (hash 548bdc59...,
--     no display column, 2026-12-09c's body): changes nothing.
--   * DESTRUCTIVE in the owner's sense (it drops the six columns, i.e. the role pages' rules in the database): run only
--     with the owner's approval of this exact operation.

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" does not exist; nothing was changed';
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN ACCESS EXCLUSIVE MODE;

DO $$
DECLARE n int; h text; b text; cols int;
BEGIN
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO b FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_catalogue(json, refcursor)');
  SELECT count(*) INTO cols FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue'
     AND column_name IN ('cShowHeading', 'cShowGroup', 'nShowOrder', 'bShowGlobal', 'bShowCase', 'cCaseLabel');
  IF n = 186 AND h = 'd3c932383d749688a889584361494dd6' AND b = 'bf0f7806a4154296b7641152e6c6926e' AND cols = 6 THEN
    RETURN;  -- the up script's state: roll back below
  END IF;
  IF n = 186 AND h = '548bdc59a601967d9e373c0bc09d0871' AND b = '28823957c0e070bfe3c0194aa9b28e94' AND cols = 0 THEN
    RETURN;  -- already rolled back: the statements below change nothing
  END IF;
  RAISE EXCEPTION 'Drift: "PermissionCatalogue" holds % rows with hash %, % display columns, et_pm_catalogue body % (expected the up script''s exact result, see the header); nothing was changed', n, h, cols, b;
END $$;

-- Back as 2026-12-09c wrote it.
CREATE OR REPLACE FUNCTION public.et_pm_catalogue(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT c."cKey", c."cHeading", c."cGroup", c."cLabel", c."bSensitive", c."nOrder", c."nPMid"
      FROM public."PermissionCatalogue" c
     ORDER BY c."nOrder";
  RETURN ref;
END $fn$;

DROP INDEX IF EXISTS public."PermissionCatalogue_nShowOrder_key";
ALTER TABLE public."PermissionCatalogue"
  DROP COLUMN IF EXISTS "cShowHeading",
  DROP COLUMN IF EXISTS "cShowGroup",
  DROP COLUMN IF EXISTS "nShowOrder",
  DROP COLUMN IF EXISTS "bShowGlobal",
  DROP COLUMN IF EXISTS "bShowCase",
  DROP COLUMN IF EXISTS "cCaseLabel";

DO $$
DECLARE n int; h text; b text;
BEGIN
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO b FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_catalogue(json, refcursor)');
  IF n <> 186 OR h IS DISTINCT FROM '548bdc59a601967d9e373c0bc09d0871' OR b IS DISTINCT FROM '28823957c0e070bfe3c0194aa9b28e94' THEN
    RAISE EXCEPTION 'Rollback check: % rows, hash %, et_pm_catalogue body % (expected 186, 548bdc59a601967d9e373c0bc09d0871, 28823957c0e070bfe3c0194aa9b28e94); nothing was changed', n, h, b;
  END IF;
END $$;

COMMIT;
