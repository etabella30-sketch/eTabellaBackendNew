-- 2026-12-09c_role_catalogue.down.sql
--
-- Rollback of 2026-12-09c_role_catalogue.up.sql. Roll back the matching coreapi and front end first (the role edit page
-- calls et_pm_catalogue, et_global_role_detail, et_global_role_coverage and et_global_role_save).
--
-- !!! WARNING: DESTRUCTIVE. This script DROPS TABLE public."RoleCatalogueGrant", public."RoleDetail" and
-- !!! public."PermissionCatalogue". "RoleCatalogueGrant" holds the only record of each role's values of the 169 new
-- !!! permissions and "RoleDetail" the only record of each role's purpose, what it applies to, the role it was based on
-- !!! and its revision; they cannot be rebuilt from the other tables. ("PermissionCatalogue" holds only the 185 rows the
-- !!! up script inserts and is rebuilt by running it again.) Do NOT run it without the owner's separate, explicit approval
-- !!! of this exact operation (Golden Rule 1). The script refuses to run unless the session setting
-- !!! etabella.drop_role_catalogue is 'yes' (always: also when the tables are empty, so the setting is the one switch).
-- !!! To keep the records, copy them first (read-only):
-- !!!   SELECT * FROM public."RoleCatalogueGrant";  SELECT * FROM public."RoleDetail";
--
-- What it does
--   1. Drops the four functions the up script created: et_global_role_save(json, refcursor),
--      et_global_role_coverage(json, refcursor), et_global_role_detail(json, refcursor), et_pm_catalogue(json, refcursor).
--   2. Drops the three tables (see the warning).
--   It replaces no function and changes no row of any other table. The roles a save created or changed through
--   et_global_rolebuilder / et_global_role_template (RoleMaster, GlobalRole, PermissionDefault, GlobalRoleLog, the cases'
--   RolePermission rows) stay as they are: they are 2026-12-04d's rows, managed there.
--
-- Safety: one transaction; the same database guard as the up script (etabella_tech_uuid only, unless the session setting
-- etabella.expected_database names another database). Then, before changing anything, in this order:
--   1. Drift guard: the live body of each of the four functions is hashed as
--      md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and the script runs only when all are the bodies the up script
--      wrote:
--        et_pm_catalogue(json, refcursor)            28823957c0e070bfe3c0194aa9b28e94
--        et_global_role_detail(json, refcursor)      5e6b1d995a244c97fde0b658ace81d28
--        et_global_role_coverage(json, refcursor)    e0488ef9ba68479e8478e2b140406c51
--        et_global_role_save(json, refcursor)        b4c9b10901f0b7849575b93e45b60dea
--      Any other body (a hand edit, a later migration's version) or a missing function stops with "Drift" and nothing is
--      changed, so the rollback never drops a function it did not write.
--   2. Release order: the script refuses while the body text (pg_proc.prosrc) of any other function, in any schema except
--      pg_* and information_schema, contains one of the four function names or one of the three table names as a whole
--      word, in any letter case. Not checked here: a name built at run time (dynamic SQL), and callers outside the
--      database (coreapi, see the first line). A view that uses a function or a table is a PostgreSQL dependency: the
--      DROPs below have no CASCADE, so they fail and nothing is changed.
--   3. Data guard: the session setting etabella.drop_role_catalogue must be 'yes' (see the warning).
-- Test: 2026-12-09c_role_catalogue.test.sql (D1: G3, RO, without the setting, with 'no', with 'yes'; D2).
-- Run (only after reading it, with the owner's approval of this exact DESTRUCTIVE operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SET etabella.drop_role_catalogue = 'yes'" -f 2026-12-09c_role_catalogue.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE f record; live text; bad text;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the role catalogue rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own bodies.
  FOR f IN SELECT * FROM (VALUES
      ('public.et_pm_catalogue(json, refcursor)',          '28823957c0e070bfe3c0194aa9b28e94'),
      ('public.et_global_role_detail(json, refcursor)',    '5e6b1d995a244c97fde0b658ace81d28'),
      ('public.et_global_role_coverage(json, refcursor)',  'e0488ef9ba68479e8478e2b140406c51'),
      ('public.et_global_role_save(json, refcursor)',      'b4c9b10901f0b7849575b93e45b60dea')) v(sig, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS DISTINCT FROM f.own THEN
      RAISE EXCEPTION 'Drift: % % (it must be the body 2026-12-09c_role_catalogue.up.sql wrote, see the header); nothing was changed',
        f.sig, CASE WHEN live IS NULL THEN 'does not exist' ELSE 'has md5 ' || live END;
    END IF;
  END LOOP;
  -- Release order (see the header): nothing else may still use what this rollback drops.
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text)
    INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
     AND p.prosrc ~* '\m(et_pm_catalogue|et_global_role_detail|et_global_role_coverage|et_global_role_save|PermissionCatalogue|RoleCatalogueGrant|RoleDetail)\M'
     AND p.oid NOT IN (SELECT r.oid FROM (SELECT to_regprocedure(s)::oid AS oid FROM unnest(ARRAY[
           'public.et_pm_catalogue(json, refcursor)', 'public.et_global_role_detail(json, refcursor)',
           'public.et_global_role_coverage(json, refcursor)', 'public.et_global_role_save(json, refcursor)']) s) r
                      WHERE r.oid IS NOT NULL);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Roll back what is built on 2026-12-09c_role_catalogue first: % still call one of its functions or read one of its tables; nothing was changed', bad;
  END IF;
  -- Data guard (see the header).
  IF COALESCE(current_setting('etabella.drop_role_catalogue', true), '') <> 'yes' THEN
    RAISE EXCEPTION 'This rollback DROPS "RoleCatalogueGrant" (% rows) and "RoleDetail" (% rows): the only record of the roles'' new permissions and details (and "PermissionCatalogue", % rows). Set etabella.drop_role_catalogue = yes only with the owner''s approval of this exact operation; nothing was changed',
      (SELECT count(*) FROM public."RoleCatalogueGrant"), (SELECT count(*) FROM public."RoleDetail"), (SELECT count(*) FROM public."PermissionCatalogue");
  END IF;
END $$;

-- 1. The four functions the up script created.
DROP FUNCTION public.et_global_role_save(json, refcursor);
DROP FUNCTION public.et_global_role_coverage(json, refcursor);
DROP FUNCTION public.et_global_role_detail(json, refcursor);
DROP FUNCTION public.et_pm_catalogue(json, refcursor);

-- 2. The three tables (DESTRUCTIVE: see the warning in the header).
DROP TABLE public."RoleCatalogueGrant";
DROP TABLE public."RoleDetail";
DROP TABLE public."PermissionCatalogue";

COMMIT;
