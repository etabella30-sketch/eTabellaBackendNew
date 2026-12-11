-- 2026-12-06c_access_limit_case_admin_target.down.sql
--
-- Rollback of 2026-12-06c_access_limit_case_admin_target.up.sql: puts back the 2026-12-05 bodies of
-- et_case_accesslimit_list (no bCaseAdmin) and et_case_accesslimit_set (a Case Admin may again limit another Case Admin).
-- CREATE OR REPLACE FUNCTION only; no row is changed. NOT run by the test. Apply 2026-12-06d's down script first if
-- 2026-12-06d is applied (its set body builds on this one); the order guard below refuses otherwise (fix round 1, M7).
-- Run (with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06c_access_limit_case_admin_target.down.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the access limit case admin rollback';
  END IF;
END $$;

-- Order guard (Task 27 fix round 1, M7): while 2026-12-06d is applied, putting back the 12-05 set body would drop the
-- 06d rule (a super admin may clear an admin's limit) and the Case Admin rule, and leave 06d's et_case_access_ended in
-- place. Refuse; the exception aborts the transaction, so nothing is changed.
DO $$
DECLARE
  h_set text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_accesslimit_set(json, refcursor)'));
BEGIN
  IF h_set = '365168ab212a760ef679c43f99574dc1' THEN
    RAISE EXCEPTION 'et_case_accesslimit_set is the 2026-12-06d body: run 2026-12-06d_access_limit_super_admin_never_ended.down.sql first; nothing was changed';
  END IF;
END $$;

-- Order guard (Task 30): while 2026-12-06g is applied, putting back these bodies would drop the active-row test (an
-- inactive TeamRelation row counts as no membership). Run 2026-12-06g_inactive_row_no_case_access.down.sql first; the
-- exception aborts the transaction, so nothing is changed.
DO $$
DECLARE
  h_list text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_accesslimit_list(json, refcursor)'));
  h_set text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_accesslimit_set(json, refcursor)'));
BEGIN
  IF h_list = '2d0c42e5666d674b6fafa7eb9c47a8f0' OR h_set = 'e75dd12fc0009fa0e50a7e20f8af5f6e' THEN
    RAISE EXCEPTION 'a 2026-12-06g body is live: run 2026-12-06g_inactive_row_no_case_access.down.sql first; nothing was changed';
  END IF;
END $$;

-- Per-case limits of every member of a case. Super admin, or a case admin of the case whose own access has not ended.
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
                                                                              WHERE um."nUserid" = m."nUserid" LIMIT 1), false))
                                      ORDER BY m."nUserid")
                       FROM (SELECT t."nUserid",
                                    CASE WHEN bool_or(t."dAccessEnd" IS NULL) THEN NULL ELSE max(t."dAccessEnd") END AS d
                               FROM public."TeamRelation" t
                              WHERE t."nCaseid" = v_case AND t."nUserid" IS NOT NULL
                              GROUP BY t."nUserid") m), '[]'::jsonb) AS "jRows";
  RETURN ref;
END $fn$;

-- Sets or clears the end date of one person in one case (all their rows there). Refusals: see the header.
CREATE OR REPLACE FUNCTION public.et_case_accesslimit_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_user uuid; v_raw json; v_end timestamptz; v_valid boolean := false;
  o_msg int := -1; o_value text;
BEGIN
  BEGIN v_actor := NULLIF(parameter->>'nMasterid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL; END;
  BEGIN v_case := NULLIF(parameter->>'nCaseid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; END;
  BEGIN v_user := NULLIF(parameter->>'nUserid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_user := NULL; END;

  IF NOT (EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin" IS TRUE)
          OR (v_case IS NOT NULL AND EXISTS (SELECT 1 FROM public."TeamRelation" t
                                              WHERE t."nCaseid" = v_case AND t."nUserid" = v_actor
                                                AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)
              AND NOT public.et_case_access_ended(v_actor, v_case))) THEN
    o_value := 'Not allowed';
  ELSIF v_case IS NULL OR v_user IS NULL
        OR NOT EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid" = v_case AND t."nUserid" = v_user) THEN
    o_value := 'Not a member';
  ELSIF EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_user AND u."isAdmin" IS TRUE) THEN
    o_value := 'Super admin cannot be limited';
  ELSIF v_user = v_actor THEN
    o_value := 'Cannot limit yourself';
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
