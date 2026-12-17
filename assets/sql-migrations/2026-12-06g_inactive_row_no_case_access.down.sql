-- 2026-12-06g_inactive_row_no_case_access.down.sql
--
-- Rollback of 2026-12-06g_inactive_row_no_case_access.up.sql: puts back the 2026-12-06d bodies of et_case_access_ended
-- and et_case_accesslimit_set, the 2026-12-06c body of et_case_accesslimit_list and the 2026-12-05 body of
-- et_case_access_state (an inactive row counts again in those four). CREATE OR REPLACE FUNCTION only; no row is
-- changed. NOT run by the Task 30 work.
-- Drift guard: each live body must be the 2026-12-06g one or the previous one (a second run changes nothing).
-- Run (with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06g_inactive_row_no_case_access.down.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the inactive row rollback';
  END IF;
END $$;

DO $$
DECLARE
  h_end text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_access_ended(uuid, uuid)'));
  h_state text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_access_state(json, refcursor)'));
  h_list text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_accesslimit_list(json, refcursor)'));
  h_set text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_accesslimit_set(json, refcursor)'));
BEGIN
  IF h_end IS NULL OR h_state IS NULL OR h_list IS NULL OR h_set IS NULL THEN
    RAISE EXCEPTION 'et_case_access_ended / et_case_access_state / et_case_accesslimit_list / et_case_accesslimit_set do not all exist; nothing was changed';
  END IF;
  IF h_end NOT IN ('e8d4cc7f4c27bcaa829fab20e3fca113', 'b00153700173bbfbe28dc705bcd4f293') THEN
    RAISE EXCEPTION 'Drift: et_case_access_ended (md5 %) is neither the 2026-12-06d body nor the 2026-12-06g body; nothing was changed', h_end;
  END IF;
  IF h_state NOT IN ('2da9beffc1d78de3c736a6243cf3d194', '2c368310afe86c21ea18db290c4aa6a6') THEN
    RAISE EXCEPTION 'Drift: et_case_access_state (md5 %) is neither the 2026-12-05 body nor the 2026-12-06g body; nothing was changed', h_state;
  END IF;
  IF h_list NOT IN ('c3469d1b0fdc8f045cc3db80d311cc5e', '2d0c42e5666d674b6fafa7eb9c47a8f0') THEN
    RAISE EXCEPTION 'Drift: et_case_accesslimit_list (md5 %) is neither the 2026-12-06c body nor the 2026-12-06g body; nothing was changed', h_list;
  END IF;
  IF h_set NOT IN ('365168ab212a760ef679c43f99574dc1', 'e75dd12fc0009fa0e50a7e20f8af5f6e') THEN
    RAISE EXCEPTION 'Drift: et_case_accesslimit_set (md5 %) is neither the 2026-12-06d body nor the 2026-12-06g body; nothing was changed', h_set;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.et_case_access_ended(p_userid uuid, p_caseid uuid) RETURNS boolean
LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT bool_and(t."dAccessEnd" IS NOT NULL AND t."dAccessEnd" <= now())
                     FROM public."TeamRelation" t
                    WHERE t."nUserid" = p_userid AND t."nCaseid" = p_caseid), false)
     AND NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_userid AND u."isAdmin" IS TRUE)
$fn$;

CREATE OR REPLACE FUNCTION public.et_case_access_state(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_user uuid; v_case uuid;
BEGIN
  BEGIN v_user := NULLIF(parameter->>'nUserid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_user := NULL; END;
  BEGIN v_case := NULLIF(parameter->>'nCaseid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; END;
  OPEN ref FOR
    SELECT EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nUserid" = v_user AND t."nCaseid" = v_case) AS "bMember",
           public.et_case_access_ended(v_user, v_case) AS "bEnded";
  RETURN ref;
END $fn$;

CREATE OR REPLACE FUNCTION public.et_case_accesslimit_list(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid; v_case uuid;
BEGIN
  BEGIN v_actor := NULLIF(parameter->>'nMasterid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL; END;
  BEGIN v_case := NULLIF(parameter->>'nCaseid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; END;
  IF NOT (EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin" IS TRUE)
          OR (v_case IS NOT NULL AND EXISTS (SELECT 1 FROM public."TeamRelation" t
                                              WHERE t."nCaseid" = v_case AND t."nUserid" = v_actor
                                                AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)
              AND NOT public.et_case_access_ended(v_actor, v_case))) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg,
           COALESCE((SELECT jsonb_agg(jsonb_build_object('nUserid', m."nUserid", 'dAccessEnd', m.d,
                                                         'bEnded', public.et_case_access_ended(m."nUserid", v_case),
                                                         'bAdmin', COALESCE((SELECT um."isAdmin" IS TRUE FROM public."UserMaster" um
                                                                              WHERE um."nUserid" = m."nUserid" LIMIT 1), false),
                                                         'bCaseAdmin', m.ca)
                                      ORDER BY m."nUserid")
                       FROM (SELECT t."nUserid",
                                    CASE WHEN bool_or(t."dAccessEnd" IS NULL) THEN NULL ELSE max(t."dAccessEnd") END AS d,
                                    bool_or(t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid) IS TRUE AS ca
                               FROM public."TeamRelation" t
                              WHERE t."nCaseid" = v_case AND t."nUserid" IS NOT NULL
                              GROUP BY t."nUserid") m), '[]'::jsonb) AS "jRows";
  RETURN ref;
END $fn$;

CREATE OR REPLACE FUNCTION public.et_case_accesslimit_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_user uuid; v_raw json; v_end timestamptz; v_valid boolean := false; v_super boolean;
  v_clear boolean; o_msg int := -1; o_value text;
BEGIN
  BEGIN v_actor := NULLIF(parameter->>'nMasterid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL; END;
  BEGIN v_case := NULLIF(parameter->>'nCaseid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; END;
  BEGIN v_user := NULLIF(parameter->>'nUserid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_user := NULL; END;
  v_super := EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin" IS TRUE);
  v_clear := COALESCE(json_typeof(parameter->'dAccessEnd') = 'null', false);

  IF NOT (v_super
          OR (v_case IS NOT NULL AND EXISTS (SELECT 1 FROM public."TeamRelation" t
                                              WHERE t."nCaseid" = v_case AND t."nUserid" = v_actor
                                                AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)
              AND NOT public.et_case_access_ended(v_actor, v_case))) THEN
    o_value := 'Not allowed';
  ELSIF v_case IS NULL OR v_user IS NULL
        OR NOT EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid" = v_case AND t."nUserid" = v_user) THEN
    o_value := 'Not a member';
  ELSIF EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_user AND u."isAdmin" IS TRUE)
        AND NOT (v_super AND v_clear) THEN
    o_value := 'Super admin cannot be limited';
  ELSIF v_user = v_actor THEN
    o_value := 'Cannot limit yourself';
  ELSIF NOT v_super AND EXISTS (SELECT 1 FROM public."TeamRelation" t
                                 WHERE t."nCaseid" = v_case AND t."nUserid" = v_user
                                   AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid) THEN
    o_value := 'A case admin cannot limit another case admin';
  ELSE
    v_raw := parameter->'dAccessEnd';
    IF v_raw IS NOT NULL THEN
      IF json_typeof(v_raw) = 'null' THEN
        v_end := NULL; v_valid := true;
      ELSIF json_typeof(v_raw) = 'string' THEN
        BEGIN
          v_end := (v_raw #>> '{}')::timestamptz;
          v_valid := isfinite(v_end);
        EXCEPTION WHEN data_exception THEN v_valid := false;
        END;
      END IF;
    END IF;
    IF NOT v_valid THEN
      o_value := 'Invalid date';
    ELSE
      UPDATE public."TeamRelation" t SET "dAccessEnd" = v_end
       WHERE t."nCaseid" = v_case AND t."nUserid" = v_user AND t."dAccessEnd" IS DISTINCT FROM v_end;
      o_msg := 1;
      o_value := 'Updated';
    END IF;
  END IF;

  IF o_msg = 1 THEN
    OPEN ref FOR SELECT o_msg AS msg, o_value AS value, v_end AS "dAccessEnd";
  ELSE
    OPEN ref FOR SELECT o_msg AS msg, o_value AS value;
  END IF;
  RETURN ref;
END $fn$;
COMMIT;
