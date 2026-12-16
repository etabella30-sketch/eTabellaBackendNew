-- 2026-12-16f_run_ocr_permission.down.sql
--
-- Rollback of 2026-12-16f_run_ocr_permission.up.sql: removes the one "PermissionCatalogue" row it added
-- ('docs.run_ocr'). Nothing else is removed or changed. Run only with the owner's yes.
--
-- It never loses a setting: while any role, team or person has a stored value for 'docs.run_ocr' ("RoleCatalogueGrant",
-- "CaseRoleCatalogueGrant", "TeamCatalogueOverride", "UserCatalogueOverride", or their logs) it refuses and changes
-- nothing. Removing such rows is a separate decision for the owner, not part of this script.
--
-- Safety: one transaction; lock_timeout 5s; etabella_tech_uuid only (or etabella.expected_database); every other
-- catalogue row must be byte for byte as before (md5 before = after) and 186 rows must remain; otherwise nothing is kept.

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
SELECT set_config('etabella.ocr_key_before', count(*)::text || ':' || md5(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder")), true)
  FROM public."PermissionCatalogue" c WHERE c."cKey" <> 'docs.run_ocr';

DO $$
DECLARE t text; k int; total int := 0;
BEGIN
  FOREACH t IN ARRAY ARRAY['RoleCatalogueGrant', 'CaseRoleCatalogueGrant', 'TeamCatalogueOverride', 'TeamCatalogueOverrideLog',
                           'UserCatalogueOverride', 'UserCatalogueOverrideLog'] LOOP
    IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
      EXECUTE format('LOCK TABLE public.%I IN SHARE ROW EXCLUSIVE MODE', t);
      EXECUTE format('SELECT count(*) FROM public.%I WHERE "cKey" = $1', t) INTO k USING 'docs.run_ocr';
      total := total + k;
    END IF;
  END LOOP;
  IF total > 0 THEN
    RAISE EXCEPTION 'Refused: % stored values exist for Run OCR (docs.run_ocr); removing the permission would lose them; nothing was changed', total;
  END IF;
END $$;

DELETE FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.run_ocr' AND "nOrder" = 187;

DO $$
DECLARE n int; h text; b text := current_setting('etabella.ocr_key_before');
BEGIN
  SELECT count(*), md5(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  IF n::text || ':' || h IS DISTINCT FROM b OR n <> 186 THEN
    RAISE EXCEPTION 'Catalogue check: another row changed or 186 rows do not remain after the delete; nothing was changed';
  END IF;
END $$;

COMMIT;
