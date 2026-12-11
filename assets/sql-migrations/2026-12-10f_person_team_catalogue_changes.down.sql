-- 2026-12-10f_person_team_catalogue_changes.down.sql
--
-- Rollback of 2026-12-10f_person_team_catalogue_changes.up.sql: drops its seven functions and its four tables.
--
-- DESTRUCTIVE once the tables hold rows: every person and team change of the new permissions, and their history, is
-- lost. Run it only with the owner's explicit approval of this exact operation, after a backup of the four tables. It
-- refuses unless the session setting etabella.drop_catalogue_overrides is 'yes':
--   SELECT set_config('etabella.drop_catalogue_overrides', 'yes', false);
-- Nothing else changes: no existing function or table was changed by the up script.
-- Guards: the database guard of the up script; each function present must have the up script's body (a function changed
-- by hand or by a later migration stops it with "Drift"); nothing present = nothing to do.
-- Before coreapi is rolled back too, its four routes answer 'Failed to fetch' / 'updation failed' (the functions are gone);
-- the legacy routes keep working.

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
DECLARE n_any int; n_own int;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  IF COALESCE(current_setting('etabella.drop_catalogue_overrides', true), '') <> 'yes' THEN
    RAISE EXCEPTION 'Refused: this rollback drops the person and team changes of the new permissions; set etabella.drop_catalogue_overrides to ''yes'' (owner approval) first; nothing was changed';
  END IF;
  SELECT count(p.oid),
         count(p.oid) FILTER (WHERE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own)
    INTO n_any, n_own
    FROM (VALUES ('public.et_user_catalogue_role(uuid, uuid)',          'c52ff75642950355cf0b2cdd0304b2f0'),
                 ('public.et_team_catalogue_verdict(uuid, uuid)',       'b093c1662b9af8a2d833df16b2b5c971'),
                 ('public.et_pm_user_catalogue(json, refcursor)',       'a6c3b250ac9e486cd7cfc7e154b117b3'),
                 ('public.et_pm_user_catalogue_set(json, refcursor)',   '39fe0b19460864600df668b4e119c418'),
                 ('public.et_pm_team_catalogue(json, refcursor)',       'b124062d60e1d5e46bf5d74d0c5c6f77'),
                 ('public.et_pm_team_catalogue_set(json, refcursor)',   '7e335c9f1b02f5b1fee189b77d450f1b'),
                 ('public.et_pm_user_catalogue_reset(json, refcursor)', 'd6e8f8d0a14a7dd7eafd532d2c430fc8')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
  IF n_any <> n_own THEN
    RAISE EXCEPTION 'Drift: % of the seven functions exist, only % with the up script''s body (changed after it ran); nothing was changed', n_any, n_own;
  END IF;
END $$;

DROP FUNCTION IF EXISTS public.et_pm_user_catalogue_reset(json, refcursor);
DROP FUNCTION IF EXISTS public.et_pm_team_catalogue_set(json, refcursor);
DROP FUNCTION IF EXISTS public.et_pm_team_catalogue(json, refcursor);
DROP FUNCTION IF EXISTS public.et_pm_user_catalogue_set(json, refcursor);
DROP FUNCTION IF EXISTS public.et_pm_user_catalogue(json, refcursor);
DROP FUNCTION IF EXISTS public.et_team_catalogue_verdict(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_user_catalogue_role(uuid, uuid);
DROP TABLE IF EXISTS public."TeamCatalogueOverrideLog";
DROP TABLE IF EXISTS public."TeamCatalogueOverride";
DROP TABLE IF EXISTS public."UserCatalogueOverrideLog";
DROP TABLE IF EXISTS public."UserCatalogueOverride";

COMMIT;
