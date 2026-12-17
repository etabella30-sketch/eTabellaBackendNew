-- 2026-12-06g_inactive_row_no_case_access.up.sql
--
-- Why
-- ---
-- Task 30 R1 (owner decision 2026-12-06, answering "Should 'Inactive' block ALL case access (pages and data), like
-- removal does?": "Yes, block all."). A TeamRelation row whose "cStatus" is not 'A' counts as NO membership everywhere
-- case access is decided, and grants nothing, the Case Admin role included. The apps' SQL texts follow in the same task
-- (tools/ci/guards/inactive-row-no-membership.spec.ts pins them); these are the database functions that count rows.
--
-- What (CREATE OR REPLACE FUNCTION only)
-- ----
--   * et_case_access_ended: the ended test reads the person's ACTIVE rows in the case when there is one; only a person
--     with no active row there keeps the previous reading over all their rows. Before, an inactive row without a limit
--     kept an active row whose limit had passed from counting as ended (bool_and over every row). Never more lenient
--     than the 2026-12-06d rule: for a person with an active row it can only turn "not ended" into "ended" (an inactive
--     row no longer outvotes the active ones); for a person with no active row it is the same answer as before. A current
--     super admin is still never ended.
--   * et_case_access_state: "bMember" = an ACTIVE row (it was any row). Not called by the apps (diagnostic / tests).
--   * et_case_accesslimit_list / et_case_accesslimit_set: the CALLER's Case Admin test needs an ACTIVE Case Admin row
--     (an inactive Case Admin is refused 'Not allowed', as a non-admin). The TARGET tests are unchanged: 'Not a member'
--     still reads any row (a super admin may still limit or clear an inactive member), and 'A case admin cannot limit
--     another case admin' still protects a Case Admin row of any status (reactivated, that person is a Case Admin again).
--
-- Rows
-- ----
-- CREATE OR REPLACE FUNCTION only. No DELETE, UPDATE, TRUNCATE, DROP or ALTER is run by this script.
--
-- Safety
-- ------
--   * One transaction; database guard as the other 2026-12 migrations (etabella.expected_database, default
--     etabella_tech_uuid).
--   * Needs 2026-12-05, 06c and 06d. Drift guard (md5 of the whitespace-collapsed body):
--       et_case_access_ended     e8d4cc7f4c27bcaa829fab20e3fca113 (2026-12-06d) | b00153700173bbfbe28dc705bcd4f293 (here)
--       et_case_access_state     2da9beffc1d78de3c736a6243cf3d194 (2026-12-05) | 2c368310afe86c21ea18db290c4aa6a6 (here)
--       et_case_accesslimit_list c3469d1b0fdc8f045cc3db80d311cc5e (2026-12-06c) | 2d0c42e5666d674b6fafa7eb9c47a8f0 (here)
--       et_case_accesslimit_set  365168ab212a760ef679c43f99574dc1 (2026-12-06d) | e75dd12fc0009fa0e50a7e20f8af5f6e (here)
--     Anything else stops with "Drift" and changes nothing. A second run changes nothing.
--   * Same signatures, languages and volatility as before.
--   * Test: 2026-12-06g_inactive_row_no_case_access.test.sql (new scratch database only).
--   * Rollback: 2026-12-06g_inactive_row_no_case_access.down.sql (restores the previous bodies). Not run.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06g_inactive_row_no_case_access.up.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the inactive row migration';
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

-- The ended rule: the active rows decide when there is one; a super admin is never ended.
CREATE OR REPLACE FUNCTION public.et_case_access_ended(p_userid uuid, p_caseid uuid) RETURNS boolean
LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT bool_and(t."dAccessEnd" IS NOT NULL AND t."dAccessEnd" <= now())
                     FROM public."TeamRelation" t
                    WHERE t."nUserid" = p_userid AND t."nCaseid" = p_caseid AND t."cStatus" = 'A'),
                  (SELECT bool_and(t."dAccessEnd" IS NOT NULL AND t."dAccessEnd" <= now())
                     FROM public."TeamRelation" t
                    WHERE t."nUserid" = p_userid AND t."nCaseid" = p_caseid), false)
     AND NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_userid AND u."isAdmin" IS TRUE)
$fn$;

-- { bMember, bEnded } for one person in one case; bMember = an active row.
CREATE OR REPLACE FUNCTION public.et_case_access_state(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_user uuid; v_case uuid;
BEGIN
  BEGIN v_user := NULLIF(parameter->>'nUserid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_user := NULL; END;
  BEGIN v_case := NULLIF(parameter->>'nCaseid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; END;
  OPEN ref FOR
    SELECT EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nUserid" = v_user AND t."nCaseid" = v_case AND t."cStatus" = 'A') AS "bMember",
           public.et_case_access_ended(v_user, v_case) AS "bEnded";
  RETURN ref;
END $fn$;

-- Per-case limits of every member of a case. Super admin, or an ACTIVE Case Admin of the case whose own access has not ended.
CREATE OR REPLACE FUNCTION public.et_case_accesslimit_list(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid; v_case uuid;
BEGIN
  BEGIN v_actor := NULLIF(parameter->>'nMasterid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL; END;
  BEGIN v_case := NULLIF(parameter->>'nCaseid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; END;
  IF NOT (EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin" IS TRUE)
          OR (v_case IS NOT NULL AND EXISTS (SELECT 1 FROM public."TeamRelation" t
                                              WHERE t."nCaseid" = v_case AND t."nUserid" = v_actor
                                                AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
                                                AND t."cStatus" = 'A')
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

-- Sets or clears the end date of one person in one case. The caller's Case Admin row must be active.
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
                                                AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
                                                AND t."cStatus" = 'A')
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
