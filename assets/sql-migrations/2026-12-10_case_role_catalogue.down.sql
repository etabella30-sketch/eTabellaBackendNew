-- 2026-12-10_case_role_catalogue.down.sql
--
-- Rollback of 2026-12-10_case_role_catalogue.up.sql. Roll back the matching coreapi and front end first (the case role
-- page calls et_case_role_detail, et_case_role_coverage and et_case_role_save).
--
-- !!! WARNING: DESTRUCTIVE. This script DROPS TABLE public."CaseRoleCatalogueGrant" and public."CaseRoleRevision".
-- !!! "CaseRoleCatalogueGrant" holds the only record of each role's values of the 169 new permissions IN EACH CASE (where
-- !!! they differ from the global value) and "CaseRoleRevision" the revision of each role in each case; they cannot be
-- !!! rebuilt from the other tables. Do NOT run it without the owner's separate, explicit approval of this exact operation
-- !!! (Golden Rule 1). The script refuses to run unless the session setting etabella.drop_case_role_catalogue is 'yes'
-- !!! (always: also when the tables are empty, so the setting is the one switch).
-- !!! To keep the records, copy them first (read-only):
-- !!!   SELECT * FROM public."CaseRoleCatalogueGrant";  SELECT * FROM public."CaseRoleRevision";
--
-- What it does
--   1. Drops the six functions the up script created: et_case_role_save(json, refcursor),
--      et_case_role_coverage(json, refcursor), et_case_role_detail(json, refcursor), et_case_role_version(uuid, uuid),
--      et_case_role_on(uuid, uuid), et_case_role_allowed(uuid, uuid).
--   2. Drops the two tables (see the warning).
--   It replaces no function and changes no row of any other table. What a save wrote through et_case_rolebuilder and
--   et_pm_update_modules (RoleMaster, CaseRole, the cases' RolePermission and UserPermission rows) and into 2026-12-09c's
--   "RoleDetail" stays as it is: those are the rows of the migrations that own those tables.
--
-- Safety: one transaction; the same database guard as the up script (etabella_tech_uuid only, unless the session setting
-- etabella.expected_database names another database). Then, before changing anything, in this order:
--   1. Drift guard: the live body of each of the six functions is hashed as
--      md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and the script runs only when all are the bodies the up script
--      wrote:
--        et_case_role_allowed(uuid, uuid)          751f46f7296a84d8d8f1bd5bcddd9c30
--        et_case_role_on(uuid, uuid)               b71584057d2f82b1480a9674e97d7f79
--        et_case_role_version(uuid, uuid)          a3b1450e15b8d49258f06d3d250843bd
--        et_case_role_detail(json, refcursor)      5321440fbad05805b34373c42a8dfb4b
--        et_case_role_coverage(json, refcursor)    175920eb0d7a43d8e5d5da63365729d4
--        et_case_role_save(json, refcursor)        092c6a34fbdb46aadddf077b52eb139c
--      Any other body (a hand edit, a later migration's version) or a missing function stops with "Drift" and nothing is
--      changed, so the rollback never drops a function it did not write.
--   2. Release order: the script refuses while the body text (pg_proc.prosrc) of any other function, in any schema except
--      pg_* and information_schema, contains one of the six function names or one of the two table names as a whole
--      word, in any letter case. Not checked here: a name built at run time (dynamic SQL), and callers outside the
--      database (coreapi, see the first line). A view that uses a function or a table is a PostgreSQL dependency: the
--      DROPs below have no CASCADE, so they fail and nothing is changed.
--   3. Data guard: the session setting etabella.drop_case_role_catalogue must be 'yes' (see the warning).
-- Order with 2026-12-09c: this rollback first. 2026-12-09c_role_catalogue.down.sql refuses while these functions read its
-- tables (its own release-order check).
-- Test: 2026-12-10_case_role_catalogue.test.sql (D1: 9c first, G, RO, without the setting, with 'no', with 'yes'; D2).
-- Run (only after reading it, with the owner's approval of this exact DESTRUCTIVE operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SET etabella.drop_case_role_catalogue = 'yes'" -f 2026-12-10_case_role_catalogue.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE f record; live text; bad text;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the case role catalogue rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own bodies.
  FOR f IN SELECT * FROM (VALUES
      ('public.et_case_role_allowed(uuid, uuid)',         '751f46f7296a84d8d8f1bd5bcddd9c30'),
      ('public.et_case_role_on(uuid, uuid)',              'b71584057d2f82b1480a9674e97d7f79'),
      ('public.et_case_role_version(uuid, uuid)',         'a3b1450e15b8d49258f06d3d250843bd'),
      ('public.et_case_role_detail(json, refcursor)',     '5321440fbad05805b34373c42a8dfb4b'),
      ('public.et_case_role_coverage(json, refcursor)',   '175920eb0d7a43d8e5d5da63365729d4'),
      ('public.et_case_role_save(json, refcursor)',       '092c6a34fbdb46aadddf077b52eb139c')) v(sig, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS DISTINCT FROM f.own THEN
      RAISE EXCEPTION 'Drift: % % (it must be the body 2026-12-10_case_role_catalogue.up.sql wrote, see the header); nothing was changed',
        f.sig, CASE WHEN live IS NULL THEN 'does not exist' ELSE 'has md5 ' || live END;
    END IF;
  END LOOP;
  -- Release order (see the header): nothing else may still use what this rollback drops.
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text)
    INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
     AND p.prosrc ~* '\m(et_case_role_allowed|et_case_role_on|et_case_role_version|et_case_role_detail|et_case_role_coverage|et_case_role_save|CaseRoleCatalogueGrant|CaseRoleRevision)\M'
     AND p.oid NOT IN (SELECT r.oid FROM (SELECT to_regprocedure(s)::oid AS oid FROM unnest(ARRAY[
           'public.et_case_role_allowed(uuid, uuid)', 'public.et_case_role_on(uuid, uuid)',
           'public.et_case_role_version(uuid, uuid)', 'public.et_case_role_detail(json, refcursor)',
           'public.et_case_role_coverage(json, refcursor)', 'public.et_case_role_save(json, refcursor)']) s) r
                      WHERE r.oid IS NOT NULL);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Roll back what is built on 2026-12-10_case_role_catalogue first: % still call one of its functions or read one of its tables; nothing was changed', bad;
  END IF;
  -- Data guard (see the header).
  IF COALESCE(current_setting('etabella.drop_case_role_catalogue', true), '') <> 'yes' THEN
    RAISE EXCEPTION 'This rollback DROPS "CaseRoleCatalogueGrant" (% rows) and "CaseRoleRevision" (% rows): the only record of the case roles'' new permissions and revisions. Set etabella.drop_case_role_catalogue = yes only with the owner''s approval of this exact operation; nothing was changed',
      (SELECT count(*) FROM public."CaseRoleCatalogueGrant"), (SELECT count(*) FROM public."CaseRoleRevision");
  END IF;
END $$;

-- 1. The six functions the up script created (callers first).
DROP FUNCTION public.et_case_role_save(json, refcursor);
DROP FUNCTION public.et_case_role_coverage(json, refcursor);
DROP FUNCTION public.et_case_role_detail(json, refcursor);
DROP FUNCTION public.et_case_role_version(uuid, uuid);
DROP FUNCTION public.et_case_role_on(uuid, uuid);
DROP FUNCTION public.et_case_role_allowed(uuid, uuid);

-- 2. The two tables (DESTRUCTIVE: see the warning in the header).
DROP TABLE public."CaseRoleCatalogueGrant";
DROP TABLE public."CaseRoleRevision";

COMMIT;
