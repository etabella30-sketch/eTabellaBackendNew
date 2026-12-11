-- 2026-12-06d_access_limit_super_admin_never_ended.down.sql
--
-- Rollback of 2026-12-06d_access_limit_super_admin_never_ended.up.sql: puts back the 2026-12-05 body of
-- et_case_access_ended (a super admin with passed limits is ended again wherever the rule is read) and the 2026-12-06c
-- body of et_case_accesslimit_set (no clear of a super-admin target). CREATE OR REPLACE FUNCTION only; no row is
-- changed. NOT run by the test.
-- Run (with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06d_access_limit_super_admin_never_ended.down.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the access limit super admin rollback';
  END IF;
END $$;

-- Order guard (Task 30): while 2026-12-06g is applied, putting back these bodies would drop the active-row test (an
-- inactive TeamRelation row counts as no membership). Run 2026-12-06g_inactive_row_no_case_access.down.sql first; the
-- exception aborts the transaction, so nothing is changed.
DO $$
DECLARE
  h_end text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_access_ended(uuid, uuid)'));
  h_set text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_accesslimit_set(json, refcursor)'));
BEGIN
  IF h_end = 'b00153700173bbfbe28dc705bcd4f293' OR h_set = 'e75dd12fc0009fa0e50a7e20f8af5f6e' THEN
    RAISE EXCEPTION 'a 2026-12-06g body is live: run 2026-12-06g_inactive_row_no_case_access.down.sql first; nothing was changed';
  END IF;
END $$;

-- The ended rule (see the header). now() is the transaction's start, so the end moment itself counts as ended.
CREATE OR REPLACE FUNCTION public.et_case_access_ended(p_userid uuid, p_caseid uuid) RETURNS boolean
LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT bool_and(t."dAccessEnd" IS NOT NULL AND t."dAccessEnd" <= now())
                     FROM public."TeamRelation" t
                    WHERE t."nUserid" = p_userid AND t."nCaseid" = p_caseid), false)
$fn$;

-- Sets or clears the end date of one person in one case. New refusal: a non-super-admin caller on a Case Admin target.
CREATE OR REPLACE FUNCTION public.et_case_accesslimit_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_user uuid; v_raw json; v_end timestamptz; v_valid boolean := false; v_super boolean;
  o_msg int := -1; o_value text;
BEGIN
  BEGIN v_actor := NULLIF(parameter->>'nMasterid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL; END;
  BEGIN v_case := NULLIF(parameter->>'nCaseid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; END;
  BEGIN v_user := NULLIF(parameter->>'nUserid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_user := NULL; END;
  v_super := EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin" IS TRUE);

  IF NOT (v_super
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
