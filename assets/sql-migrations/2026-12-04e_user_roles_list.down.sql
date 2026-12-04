-- 2026-12-04e_user_roles_list.down.sql
--
-- Rollback of 2026-12-04e_user_roles_list.up.sql. Roll back the matching coreapi first (GET permission/userroles and
-- POST permission/userrole call the functions this script drops).
--
-- What it does
--   Drops the two functions the up script created: et_global_userroles(json, refcursor) and
--   et_global_userrole_set(json, refcursor). No table, row or other function is created, changed or dropped here, and no
--   data is lost. (Role changes already made through et_global_userrole_set stay as they are: they are ordinary
--   TeamRelation / UserPermission rows.)
--
-- Safety: one transaction; the same database guard as the up script (etabella_tech_uuid only, unless the session setting
-- etabella.expected_database names another database). Then, before changing anything, in this order:
--   1. Drift guard: the live body of each function is hashed as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and
--      the script runs only when both are the bodies the up script wrote:
--        et_global_userroles(json, refcursor)       8bb0f0b482288af6e208eb60f8278a95
--        et_global_userrole_set(json, refcursor)    020eb9e091dba956fb4d19204ea67e5e
--      Any other body (a hand edit, a later migration's version) or a missing function stops with "Drift" and nothing is
--      changed, so the rollback never drops a function it did not write.
--   2. Release order: the script refuses while the body text (pg_proc.prosrc) of any other function, in any schema except
--      pg_* and information_schema, contains et_global_userroles or et_global_userrole_set as a whole word, in any letter
--      case. Not checked here: a name built at run time (dynamic SQL), and callers outside the database (coreapi, see the
--      first line). A view that uses a function is a PostgreSQL dependency: the DROPs below have no CASCADE, so they fail
--      and nothing is changed.
-- Release order of the whole set: this rollback first, then 2026-12-04d, 2026-12-04c, 2026-12-04b, 2026-12-04_case_roles.
-- Test: 2026-12-04e_user_roles_list.test.sql (G3, G3b, G4, G4b, RO, RO2, D2, D3).
-- Run (only after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-04e_user_roles_list.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE f record; live text; bad text;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the user roles list rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own bodies.
  FOR f IN SELECT * FROM (VALUES
      ('public.et_global_userroles(json, refcursor)', '8bb0f0b482288af6e208eb60f8278a95'),
      ('public.et_global_userrole_set(json, refcursor)', '020eb9e091dba956fb4d19204ea67e5e')) v(sig, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS DISTINCT FROM f.own THEN
      RAISE EXCEPTION 'Drift: % % (it must be the body 2026-12-04e_user_roles_list.up.sql wrote, see the header); nothing was changed',
        f.sig, CASE WHEN live IS NULL THEN 'does not exist' ELSE 'has md5 ' || live END;
    END IF;
  END LOOP;
  -- Release order (see the header): nothing else may still call the functions this rollback drops.
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text)
    INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
     AND p.prosrc ~* '\m(et_global_userroles|et_global_userrole_set)\M'
     AND p.oid IS DISTINCT FROM to_regprocedure('public.et_global_userroles(json, refcursor)')::oid
     AND p.oid IS DISTINCT FROM to_regprocedure('public.et_global_userrole_set(json, refcursor)')::oid;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Roll back what is built on 2026-12-04e_user_roles_list first: % still call et_global_userroles or et_global_userrole_set; nothing was changed', bad;
  END IF;
END $$;

DROP FUNCTION public.et_global_userrole_set(json, refcursor);
DROP FUNCTION public.et_global_userroles(json, refcursor);

COMMIT;
