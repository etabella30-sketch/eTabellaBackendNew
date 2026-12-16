-- 2026-12-16i_delete_permission.down.sql
--
-- Rollback of 2026-12-16i_delete_permission.up.sql: removes the one "PermissionCatalogue" row it added
-- ('docs.delete_files_and_folders'). Nothing else is removed or changed. Run only with the owner's yes.
--
-- It never loses a setting: while any role, team or person has a stored value for the key ("RoleCatalogueGrant",
-- "CaseRoleCatalogueGrant", "TeamCatalogueOverride", "UserCatalogueOverride", or their logs) it refuses and changes
-- nothing. Removing such rows is a separate decision for the owner, not part of this script.
--
-- Safety: one transaction; lock_timeout 5s; etabella_tech_uuid only (or etabella.expected_database); every other
-- catalogue row must be byte for byte as before (md5 before = after) and 187 rows must remain; otherwise nothing is kept.
BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN SHARE ROW EXCLUSIVE MODE;

-- The other rows as they are now (count and md5), kept for this transaction only.
SELECT set_config('etabella.delete_key_before', count(*)::text || ':' || md5(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder")), true)
  FROM public."PermissionCatalogue" c WHERE c."cKey" <> 'docs.delete_files_and_folders';

DO $$
DECLARE t text; k int; total int := 0;
BEGIN
  FOREACH t IN ARRAY ARRAY['RoleCatalogueGrant', 'CaseRoleCatalogueGrant', 'TeamCatalogueOverride', 'TeamCatalogueOverrideLog',
                           'UserCatalogueOverride', 'UserCatalogueOverrideLog'] LOOP
    IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
      EXECUTE format('LOCK TABLE public.%I IN SHARE ROW EXCLUSIVE MODE', t);
      EXECUTE format('SELECT count(*) FROM public.%I WHERE "cKey" = $1', t) INTO k USING 'docs.delete_files_and_folders';
      total := total + k;
    END IF;
  END LOOP;
  IF total > 0 THEN
    RAISE EXCEPTION 'Refused: % stored values exist for Delete files, folders and sections (docs.delete_files_and_folders); removing the permission would lose them; nothing was changed', total;
  END IF;
END $$;

DELETE FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.delete_files_and_folders' AND "nOrder" = 188;

DO $$
DECLARE n int; h text; b text := current_setting('etabella.delete_key_before');
BEGIN
  SELECT count(*), md5(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  IF n::text || ':' || h IS DISTINCT FROM b OR n <> 187 THEN
    RAISE EXCEPTION 'Catalogue check: another row changed or 187 rows do not remain after the delete; nothing was changed';
  END IF;
END $$;

COMMIT;
