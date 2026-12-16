-- 2026-12-16i_delete_permission.test.sql — isolated stack only, inside ONE transaction that is rolled back.
-- Run:  docker exec -i iso-postgres psql -U postgres -d etabella -v ON_ERROR_STOP=1 \
--         -v up=/tmp/delkey/up.sql -v down=/tmp/delkey/down.sql -f /tmp/delkey/wrap.sql
-- (copies of up/down with their own BEGIN;/COMMIT; lines removed; wrap = "BEGIN; \i test; ROLLBACK;").
-- Checks: up adds exactly the one row and leaves every other row as it was; up twice changes nothing; the key is off
-- for every role (no grant row) and on for a super admin; down refuses while a role has a value and removes the row
-- when none has.
\set ON_ERROR_STOP 1
SET client_min_messages = notice;
SELECT set_config('etabella.expected_database', current_database(), true);

CREATE FUNCTION pg_temp.ok(name text, cond boolean) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF cond IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %', name; END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;

CREATE TEMP TABLE before_rows AS SELECT to_jsonb(c)::text AS r FROM public."PermissionCatalogue" c;
SELECT pg_temp.ok('starts at 187 rows without the key', (SELECT count(*) FROM before_rows) = 187
  AND NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.delete_files_and_folders'));

\i :up
SELECT pg_temp.ok('up adds the one row, Documents > Document Store, Sensitive, both role pages',
  (SELECT count(*) FROM public."PermissionCatalogue") = 188
  AND EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.delete_files_and_folders' AND "cShowHeading" = 'Documents'
              AND "cShowGroup" = 'Document Store' AND "bSensitive" AND "bShowGlobal" AND "bShowCase" AND "nShowOrder" = 188));
SELECT pg_temp.ok('every other row is as it was',
  NOT EXISTS (SELECT r FROM before_rows EXCEPT SELECT to_jsonb(c)::text FROM public."PermissionCatalogue" c));
SELECT pg_temp.ok('no role has it on', NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" WHERE "cKey" = 'docs.delete_files_and_folders')
  AND NOT EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant" WHERE "cKey" = 'docs.delete_files_and_folders'));
SELECT pg_temp.ok('a super admin has it in any open case',
  (SELECT bool_and(public.et_my_case_allows(cm."nCaseid", u."nUserid", 'docs.delete_files_and_folders'))
     FROM (SELECT "nUserid" FROM "UserMaster" WHERE "isAdmin" IS TRUE LIMIT 1) u
     CROSS JOIN (SELECT "nCaseid" FROM "CaseMaster" LIMIT 3) cm) IS NOT FALSE);

\i :up
SELECT pg_temp.ok('up a second time changes nothing', (SELECT count(*) FROM public."PermissionCatalogue") = 188);

-- down with no stored value removes the row (undone at once by the savepoint)
SAVEPOINT before_down_ok;
\i :down
SELECT pg_temp.ok('down removes the one row and leaves 187', (SELECT count(*) FROM public."PermissionCatalogue") = 187
  AND NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.delete_files_and_folders')
  AND NOT EXISTS (SELECT r FROM before_rows EXCEPT SELECT to_jsonb(c)::text FROM public."PermissionCatalogue" c));
ROLLBACK TO SAVEPOINT before_down_ok;

-- down refuses while a role has a stored value (stored here only, inside this rolled-back transaction)
INSERT INTO public."RoleCatalogueGrant" ("nRoleid", "cKey", "bOn", "dUpdateDt")
SELECT "nRoleid", 'docs.delete_files_and_folders', false, now() FROM public."RoleCatalogueGrant" LIMIT 1;
SELECT pg_temp.ok('a role now holds a value', EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" WHERE "cKey" = 'docs.delete_files_and_folders'));
SAVEPOINT before_down_refused;
\set ON_ERROR_STOP 0
\i :down
\set ON_ERROR_STOP 1
ROLLBACK TO SAVEPOINT before_down_refused;
SELECT pg_temp.ok('down refused: the row is still there', EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.delete_files_and_folders'));
