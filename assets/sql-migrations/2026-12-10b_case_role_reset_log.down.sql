-- 2026-12-10b_case_role_reset_log.down.sql
--
-- Rollback of 2026-12-10b_case_role_reset_log.up.sql: et_case_role_on and et_case_role_save get their 2026-12-10 bodies
-- back (copied verbatim from 2026-12-10_case_role_catalogue.up.sql), et_case_role_reset is dropped, the table
-- "CaseRoleLog" is dropped and the column "CaseRoleCatalogueGrant"."bFollow" is dropped. Nothing else is touched: no
-- other function, table or row (the rows of "CaseRoleCatalogueGrant" stay, without the column).
--
-- DESTRUCTIVE once the up script has been used:
--   * every "CaseRoleLog" row (the history of case role saves and resets) is gone for good;
--   * every row marked "follow global" by a reset loses its mark and is read again as an explicit case value with the
--     bOn it held before the reset: a default or global role that was reset to default in a case then shows (and is
--     saved with) its OLD case values for those keys instead of following the global role.
-- So it refuses unless the session setting etabella.drop_case_role_reset_log is 'yes' (it reports how many log rows and
-- marked rows exist). Take a backup of both first, e.g.
--   \copy (SELECT * FROM public."CaseRoleLog") TO 'case_role_log.csv' CSV HEADER
--   \copy (SELECT * FROM public."CaseRoleCatalogueGrant" WHERE "bFollow") TO 'case_role_marked.csv' CSV HEADER
-- Run it only with the owner's approval of this exact operation, and only after the coreapi route
-- POST permission/caserole/reset is gone (otherwise it answers 'Failed').
--
-- Guards (each stops the script with nothing changed):
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Drift: the three functions must hold the up script's bodies and the column and the table must exist:
--       et_case_role_on(uuid, uuid)            fb394d48cafc5912b4c0e3b5efd52f6f
--       et_case_role_save(json, refcursor)     ed4c6cdb52b7ca7395227d415629ec0e
--       et_case_role_reset(json, refcursor)    41b3407f9128b965dd83fad3ad4db024
--   * Release order: no other function of the public schema may name et_case_role_reset, "CaseRoleLog" or "bFollow"
--     (a later migration that uses them must be rolled back first).
--   * The session setting above.
--   * After the change: et_case_role_on and et_case_role_save must hold their 2026-12-10 bodies
--     (b71584057d2f82b1480a9674e97d7f79, 092c6a34fbdb46aadddf077b52eb139c) and the function, the table and the column
--     must be gone.
-- Read-only check before running:
--   SELECT (SELECT count(*) FROM public."CaseRoleLog") AS log_rows,
--          (SELECT count(*) FROM public."CaseRoleCatalogueGrant" WHERE "bFollow") AS marked_rows;
-- Run (scratch databases: SET etabella.expected_database first):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SET etabella.drop_case_role_reset_log = 'yes'" \
--        -f 2026-12-10b_case_role_reset_log.down.sql
--   (or in one psql session: SET etabella.drop_case_role_reset_log = 'yes'; \i 2026-12-10b_case_role_reset_log.down.sql)

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the case role reset and log rollback';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.fn)
    INTO bad
    FROM (SELECT t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              ('et_case_role_on(uuid, uuid)',             'fb394d48cafc5912b4c0e3b5efd52f6f'),
              ('et_case_role_save(json, refcursor)',      'ed4c6cdb52b7ca7395227d415629ec0e'),
              ('et_case_role_reset(json, refcursor)',     '41b3407f9128b965dd83fad3ad4db024')
            ) t(fn, own)) v
   WHERE v.live IS DISTINCT FROM v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (expected the bodies of 2026-12-10b_case_role_reset_log.up.sql, see the header); nothing was changed', bad;
  END IF;
  IF to_regclass('public."CaseRoleLog"') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns c
                     WHERE c.table_schema = 'public' AND c.table_name = 'CaseRoleCatalogueGrant' AND c.column_name = 'bFollow') THEN
    RAISE EXCEPTION 'Drift: the table "CaseRoleLog" or the column "CaseRoleCatalogueGrant"."bFollow" does not exist; nothing was changed';
  END IF;
  -- Release order: nothing else may use what this rollback removes.
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text) INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.oid NOT IN (SELECT to_regprocedure('public.' || s) FROM unnest(ARRAY['et_case_role_on(uuid, uuid)',
                         'et_case_role_save(json, refcursor)', 'et_case_role_reset(json, refcursor)']) s)
     AND p.prosrc ~* '\m(et_case_role_reset|CaseRoleLog|bFollow)\M';
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Release order: % use et_case_role_reset, "CaseRoleLog" or "bFollow" (roll back the migration that added them first); nothing was changed', bad;
  END IF;
END $$;

-- The data guard (see the header): this rollback is DESTRUCTIVE once a log row or a mark exists.
DO $$
DECLARE n_log bigint; n_mark bigint;
BEGIN
  SELECT count(*) INTO n_log FROM public."CaseRoleLog";
  SELECT count(*) INTO n_mark FROM public."CaseRoleCatalogueGrant" k WHERE k."bFollow";
  IF COALESCE(current_setting('etabella.drop_case_role_reset_log', true), '') <> 'yes' THEN
    RAISE EXCEPTION 'Not rolled back: this drops "CaseRoleLog" (% rows, lost for good) and the column "bFollow" (% marked rows then read as their old explicit case values). Back them up and SET etabella.drop_case_role_reset_log = ''yes'' in this session to proceed (see the header); nothing was changed', n_log, n_mark;
  END IF;
END $$;

-- The 2026-12-10 bodies (copied verbatim from 2026-12-10_case_role_catalogue.up.sql).
-- Restored (2026-12-10 body): et_case_role_on.
CREATE OR REPLACE FUNCTION public.et_case_role_on(p_case uuid, p_role uuid)
RETURNS text[] LANGUAGE sql STABLE AS $fn$
  WITH den AS (SELECT d."nPMid" FROM public.et_role_denials(p_case, p_role) d)
  SELECT COALESCE(array_agg(c."cKey" ORDER BY c."nOrder"), '{}'::text[])
    FROM public."PermissionCatalogue" c
    LEFT JOIN public."CaseRoleCatalogueGrant" k ON k."nCaseid" = p_case AND k."nRoleid" = p_role AND k."cKey" = c."cKey"
    LEFT JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = p_role AND g."cKey" = c."cKey"
   WHERE CASE WHEN c."nPMid" IS NOT NULL THEN NOT EXISTS (SELECT 1 FROM den WHERE den."nPMid" = c."nPMid")
              ELSE COALESCE(k."bOn", g."bOn", false) END;
$fn$;

-- Restored (2026-12-10 body): et_case_role_save.
CREATE OR REPLACE FUNCTION public.et_case_role_save(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_role uuid; v_based uuid; v_ok boolean := true; v_create boolean; v_custom boolean;
  v_name text := regexp_replace(parameter->>'cRole', '^\s+|\s+$', '', 'g');
  v_purpose text := NULLIF(regexp_replace(COALESCE(parameter->>'cPurpose', ''), '^\s+|\s+$', '', 'g'), '');
  v_applies text := parameter->>'cAppliesTo';
  v_given text := NULLIF(parameter->>'cVersion', '');
  v_raw jsonb := (parameter::jsonb)->'jOn';
  v_on text[]; v_pm int[]; v_val boolean[]; i int; v_cur refcursor; v_row record;
  o_value text; o_version text;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; v_ok := false;
  END;
  BEGIN
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    v_based := NULLIF(parameter->>'nBasedOnRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  v_create := v_role IS NULL;
  -- jOn: a JSON array of keys (strings), or a JSON string holding one; each key once.
  IF v_raw IS NOT NULL AND jsonb_typeof(v_raw) = 'string' THEN
    BEGIN
      v_raw := (v_raw #>> '{}')::jsonb;
    EXCEPTION WHEN invalid_text_representation THEN
      v_raw := NULL;
    END;
  END IF;
  IF v_raw IS NULL OR jsonb_typeof(v_raw) <> 'array'
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_raw) e WHERE jsonb_typeof(e) <> 'string') THEN
    v_ok := false;
  ELSE
    SELECT COALESCE(array_agg(DISTINCT e #>> '{}'), '{}'::text[]) INTO v_on FROM jsonb_array_elements(v_raw) e;
  END IF;

  IF NOT public.et_case_role_allowed(v_actor, v_case) THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok OR v_case IS NULL
        OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = v_case)
        OR (v_create AND v_applies IS NULL)
        OR (v_applies IS NOT NULL AND v_applies NOT IN ('sessions', 'case', 'party', 'teams'))
        OR COALESCE(length(v_purpose), 0) > 200
        OR (NOT v_create AND v_given IS NULL) THEN
    o_value := 'Invalid request';
  ELSIF EXISTS (SELECT 1 FROM unnest(v_on) k WHERE NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."cKey" = k)) THEN
    o_value := 'Unknown permission';
  -- The keys of the existing case writers, in their order (et_pm_update_modules: the global key shared through the
  -- seed, the case's key, then et_user_perm's), held until the end of the transaction: the role and its version read
  -- below cannot move before the commit. The inner calls take them again (re-entrant).
  ELSIF NOT public.et_global_roles_lock(false) THEN
    o_value := 'Roles are being updated, try again';
  ELSE
    PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
    IF NOT v_create AND NOT public.et_role_valid_for_case(v_role, v_case) THEN
      o_value := 'Role not found';
    ELSIF NOT v_create THEN
      o_version := public.et_case_role_version(v_case, v_role);
      IF o_version IS DISTINCT FROM v_given THEN
        o_value := 'Changed since you opened it';
      ELSE
        o_version := NULL;
      END IF;
    END IF;
  END IF;

  IF o_value IS NULL THEN
    -- The calls and the upserts in one block: a refusal of a call raises 'ETRS1', the block is rolled back and the save
    -- answers that refusal; nothing is written.
    BEGIN
      IF v_create THEN
        v_cur := 'et_case_role_save_build';
        PERFORM public.et_case_rolebuilder(jsonb_build_object('nMasterid', v_actor, 'nCaseid', v_case, 'permission', 'N',
                  'cRole', COALESCE(v_name, ''),
                  'nCopyRoleid', COALESCE(v_based, 'acbac68b-0921-457d-8a6a-543197cfa312'::uuid))::json, v_cur);
        FETCH v_cur INTO v_row;
        CLOSE v_cur;
        IF v_row.msg IS DISTINCT FROM 1 THEN
          RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
        END IF;
        v_role := v_row."nRoleid";
        v_custom := true;
      ELSE
        v_custom := EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = v_role AND cr."nCaseid" = v_case);
        -- A case role of this case given another name: renamed by the builder. A default or global role's name is
        -- never changed here.
        IF v_custom AND v_name IS NOT NULL
           AND v_name IS DISTINCT FROM (SELECT r."cRole"::text FROM public."RoleMaster" r WHERE r."nRoleid" = v_role) THEN
          v_cur := 'et_case_role_save_build';
          PERFORM public.et_case_rolebuilder(jsonb_build_object('nMasterid', v_actor, 'nCaseid', v_case, 'permission', 'E',
                    'nRoleid', v_role, 'cRole', v_name)::json, v_cur);
          FETCH v_cur INTO v_row;
          CLOSE v_cur;
          IF v_row.msg IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
          END IF;
        END IF;
      END IF;

      -- The legacy modules to change (bValue true = allowed): each catalogue module whose value in the case differs from
      -- jOn; on a create from Blank also each module the catalogue does not list that the new role does not deny yet.
      SELECT COALESCE(array_agg(x.m ORDER BY x.m), '{}'::int[]), COALESCE(array_agg(x.v ORDER BY x.m), '{}'::boolean[])
        INTO v_pm, v_val
        FROM (SELECT c."nPMid" AS m, (c."cKey" = ANY (v_on)) AS v
                FROM public."PermissionCatalogue" c
               WHERE c."nPMid" IS NOT NULL
                 AND (c."cKey" = ANY (v_on)) = EXISTS (SELECT 1 FROM public.et_role_denials(v_case, v_role) d WHERE d."nPMid" = c."nPMid")
              UNION
              SELECT pm."nPMid", false
                FROM public."PermissionModule" pm
               WHERE v_create AND v_based IS NULL AND pm."nPMid" IS NOT NULL
                 AND NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."nPMid" = pm."nPMid")
                 AND NOT EXISTS (SELECT 1 FROM public.et_role_denials(v_case, v_role) d WHERE d."nPMid" = pm."nPMid")) x;
      FOR i IN 1 .. COALESCE(array_length(v_pm, 1), 0) LOOP
        v_cur := 'et_case_role_save_module';
        PERFORM public.et_pm_update_modules(jsonb_build_object('nMasterid', v_actor, 'nCaseid', v_case, 'nRoleid', v_role,
                  'nPMid', v_pm[i], 'bValue', v_val[i])::json, v_cur);
        FETCH v_cur INTO v_row;
        CLOSE v_cur;
        IF v_row.msg IS DISTINCT FROM 1 THEN
          RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
        END IF;
      END LOOP;

      -- The new permissions: only the keys whose value in the case changes (no case row = the global value, no global
      -- row = off).
      INSERT INTO public."CaseRoleCatalogueGrant" AS k ("nCaseid", "nRoleid", "cKey", "bOn", "dUpdateDt")
      SELECT v_case, v_role, c."cKey", c."cKey" = ANY (v_on), now()
        FROM public."PermissionCatalogue" c
        LEFT JOIN public."CaseRoleCatalogueGrant" x ON x."nCaseid" = v_case AND x."nRoleid" = v_role AND x."cKey" = c."cKey"
        LEFT JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = v_role AND g."cKey" = c."cKey"
       WHERE c."nPMid" IS NULL
         AND (c."cKey" = ANY (v_on)) IS DISTINCT FROM COALESCE(x."bOn", g."bOn", false)
      ON CONFLICT ("nCaseid", "nRoleid", "cKey") DO UPDATE SET "bOn" = EXCLUDED."bOn", "dUpdateDt" = EXCLUDED."dUpdateDt";

      -- The details of a case role of this case (a default or global role keeps its global details).
      IF v_custom THEN
        INSERT INTO public."RoleDetail" AS d ("nRoleid", "cPurpose", "cAppliesTo", "nBasedOnRoleid", "nRev", "nUpdateid", "dUpdateDt")
        VALUES (v_role, v_purpose, v_applies, CASE WHEN v_create THEN v_based END, 1, v_actor, now())
        ON CONFLICT ("nRoleid") DO UPDATE SET "cPurpose" = EXCLUDED."cPurpose",
               "cAppliesTo" = COALESCE(EXCLUDED."cAppliesTo", d."cAppliesTo"),
               "nRev" = d."nRev" + 1, "nUpdateid" = EXCLUDED."nUpdateid", "dUpdateDt" = EXCLUDED."dUpdateDt";
      END IF;

      INSERT INTO public."CaseRoleRevision" AS v ("nCaseid", "nRoleid", "nRev", "nUpdateid", "dUpdateDt")
      VALUES (v_case, v_role, 1, v_actor, now())
      ON CONFLICT ("nCaseid", "nRoleid") DO UPDATE SET "nRev" = v."nRev" + 1, "nUpdateid" = EXCLUDED."nUpdateid",
             "dUpdateDt" = EXCLUDED."dUpdateDt";
    EXCEPTION WHEN SQLSTATE 'ETRS1' THEN
      o_value := SQLERRM;
      IF v_create THEN
        v_role := NULL;
      END IF;
    END;
  END IF;

  IF o_value IS NULL THEN
    o_version := public.et_case_role_version(v_case, v_role);
  END IF;
  OPEN ref FOR SELECT CASE WHEN o_value IS NULL THEN 1 ELSE -1 END AS msg, COALESCE(o_value, 'Saved') AS value,
                      v_role AS "nRoleid", o_version AS "cVersion";
  RETURN ref;
END $fn$;

-- What the up script added.
DROP FUNCTION public.et_case_role_reset(json, refcursor);
DROP TABLE public."CaseRoleLog";
ALTER TABLE public."CaseRoleCatalogueGrant" DROP COLUMN "bFollow";

-- After the change (see the header).
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(v.fn || ' has md5 ' || COALESCE(v.live, 'none'), '; ' ORDER BY v.fn)
    INTO bad
    FROM (SELECT t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              ('et_case_role_on(uuid, uuid)',             'b71584057d2f82b1480a9674e97d7f79'),
              ('et_case_role_save(json, refcursor)',      '092c6a34fbdb46aadddf077b52eb139c')
            ) t(fn, own)) v
   WHERE v.live IS DISTINCT FROM v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Hash check: % after the rollback (expected the 2026-12-10 bodies); nothing was changed', bad;
  END IF;
  IF to_regprocedure('public.et_case_role_reset(json, refcursor)') IS NOT NULL OR to_regclass('public."CaseRoleLog"') IS NOT NULL
     OR EXISTS (SELECT 1 FROM information_schema.columns c
                 WHERE c.table_schema = 'public' AND c.table_name = 'CaseRoleCatalogueGrant' AND c.column_name = 'bFollow') THEN
    RAISE EXCEPTION 'Rollback check: the function, the table or the column is still there; nothing was changed';
  END IF;
END $$;

COMMIT;
