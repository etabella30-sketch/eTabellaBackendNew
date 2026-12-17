-- 2026-12-11a_my_admin_scope.down.sql
--
-- Rollback of 2026-12-11a_my_admin_scope.up.sql: drops its five functions. No table and no row is touched (the up
-- script created none). coreapi routes permission/myadmin and permission/mycatalogue answer an error without them, so
-- roll coreapi back first.
--
-- Safety: one transaction; the database guard (etabella_tech_uuid unless etabella.expected_database names another);
-- each function must be missing or have the up script's own body (hashes in the up script's header), else "Drift" and
-- nothing is dropped. A second run changes nothing.
-- Run (with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-11a_my_admin_scope.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
DECLARE n_own int; n_any int;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  SELECT count(p.oid),
         count(p.oid) FILTER (WHERE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own)
    INTO n_any, n_own
    FROM (VALUES ('public.et_my_case_catalogue(uuid, uuid)',      '9ed268ea0d9eddad35e455a2086fbaa4'),
                 ('public.et_my_case_allows(uuid, uuid, text)',   'b2ccf475b7b7df65ba0e3be602e06b67'),
                 ('public.et_my_admin_cases(uuid)',               'cad038de2e52e4af299dcb1af02db0eb'),
                 ('public.et_pm_my_admin(json, refcursor)',       '94e7dfd0fe6f93a50aeb7a696344eebf'),
                 ('public.et_pm_my_catalogue(json, refcursor)',   '658f0e6b9c4ea388e004e0b824f80351')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
  IF n_any <> n_own THEN
    RAISE EXCEPTION 'Drift: % of the five functions exist, only % with the up script''s body; nothing was dropped', n_any, n_own;
  END IF;
END $$;

DROP FUNCTION IF EXISTS public.et_pm_my_catalogue(json, refcursor);
DROP FUNCTION IF EXISTS public.et_pm_my_admin(json, refcursor);
DROP FUNCTION IF EXISTS public.et_my_admin_cases(uuid);
DROP FUNCTION IF EXISTS public.et_my_case_allows(uuid, uuid, text);
DROP FUNCTION IF EXISTS public.et_my_case_catalogue(uuid, uuid);

COMMIT;
