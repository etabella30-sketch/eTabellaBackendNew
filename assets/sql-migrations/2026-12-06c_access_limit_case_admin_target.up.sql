-- 2026-12-06c_access_limit_case_admin_target.up.sql
--
-- Why
-- ---
-- Task 27 R1 (go-live list item 4, owner ruling; overrides spec D5): a Case Admin may set or clear an access limit only on
-- ORDINARY members of their own case. Before this script a Case Admin could end another Case Admin of the same case,
-- the case owner included (ledger F7). A super admin may still limit a Case Admin.
--
-- What
-- ----
--   * et_case_accesslimit_set (replaced): one new refusal, after 'Cannot limit yourself' and before the date check:
--       the caller is NOT a super admin (UserMaster.isAdmin IS TRUE) and the target holds the Case Admin role in the case
--       (a TeamRelation row of the case with nRoleid 8632ee5c-e854-411c-b83d-c21656ad39ac, any cStatus: the notion
--       CASE_ADMIN_SQL / isCaseAdmin / CaseAdminMiddleware use) -> { msg -1, value 'A case admin cannot limit another
--       case admin' }, nothing written. Everything else is the 2026-12-05 body.
--   * et_case_accesslimit_list (replaced): each jRows entry gains bCaseAdmin (the member holds the Case Admin role in the
--       case), so screens can hide the control. Everything else is the 2026-12-05 body.
--
-- Rows
-- ----
-- CREATE OR REPLACE FUNCTION only. No DELETE, UPDATE, TRUNCATE, DROP or ALTER; no row is read differently except by the
-- two functions above.
--
-- Safety
-- ------
--   * One transaction; database guard as the other 2026-12 migrations (etabella_tech_uuid unless the session setting
--     etabella.expected_database names another database).
--   * Needs 2026-12-05_case_access_limit.up.sql. Drift guard: each function's live body, hashed as
--     md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), must be the 2026-12-05 body or this script's own:
--       et_case_accesslimit_set   0989a0046d75c07bd339bed8599ed371 (2026-12-05) | 049f4657758f20e1ce69bcd35070e06f (here)
--       et_case_accesslimit_list  b261cc5f19b81c148087e93ebc58c7ee (2026-12-05) | c3469d1b0fdc8f045cc3db80d311cc5e (here)
--     Anything else stops with "Drift" and changes nothing.
--   * Test: 2026-12-06c_access_limit_case_admin_target.test.sql (new scratch database only).
--   * Rollback: 2026-12-06c_access_limit_case_admin_target.down.sql (restores the 2026-12-05 bodies). Not run.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06c_access_limit_case_admin_target.up.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the access limit case admin migration';
  END IF;
END $$;

DO $$
DECLARE
  h_set  text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.et_case_accesslimit_set(json, refcursor)'));
  h_list text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.et_case_accesslimit_list(json, refcursor)'));
BEGIN
  IF h_set IS NULL OR h_list IS NULL THEN
    RAISE EXCEPTION 'et_case_accesslimit_set / _list do not exist (apply 2026-12-05_case_access_limit first); nothing was changed';
  END IF;
  IF h_set NOT IN ('0989a0046d75c07bd339bed8599ed371', '049f4657758f20e1ce69bcd35070e06f') THEN
    RAISE EXCEPTION 'Drift: et_case_accesslimit_set (md5 %) is neither the 2026-12-05 body nor this script''s own; nothing was changed', h_set;
  END IF;
  IF h_list NOT IN ('b261cc5f19b81c148087e93ebc58c7ee', 'c3469d1b0fdc8f045cc3db80d311cc5e') THEN
    RAISE EXCEPTION 'Drift: et_case_accesslimit_list (md5 %) is neither the 2026-12-05 body nor this script''s own; nothing was changed', h_list;
  END IF;
END $$;

-- Per-case limits of every member of a case, with bAdmin and (new) bCaseAdmin.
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
