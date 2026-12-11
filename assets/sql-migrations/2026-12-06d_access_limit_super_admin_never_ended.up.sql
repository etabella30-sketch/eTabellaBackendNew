-- 2026-12-06d_access_limit_super_admin_never_ended.up.sql
--
-- Why
-- ---
-- Task 27 R2 (spec line 36: "A super admin is never limited"; ledger I4). A person whose limit had passed and who was
-- later made a super admin stayed "ended" wherever the rule is read in SQL (activity feed, notifications, mark
-- audience, the admin users list, ...), and the limit could not be cleared because et_case_accesslimit_set refused every
-- change on a super-admin target.
--
-- What
-- ----
--   * et_case_access_ended (replaced): the 2026-12-05 rule AND the person is not a super admin
--     (UserMaster.isAdmin IS TRUE). A current super admin is never ended, whatever "dAccessEnd" holds; demoted again,
--     the stored value counts again. Every ended test in SQL and in the apps calls this one function (Task 27 report,
--     A.2), so the read-time rule covers them all. No stored "dAccessEnd" is written or cleared (golden rule 1).
--   * et_case_accesslimit_set (replaced): a super admin caller may CLEAR (JSON null) the limit of a super-admin target.
--     A non-null value on a super-admin target stays refused ('Super admin cannot be limited'), and so does any change
--     by a caller who is not a super admin. Everything else is the 2026-12-06c body.
--
-- Rows
-- ----
-- CREATE OR REPLACE FUNCTION only. No DELETE, UPDATE, TRUNCATE, DROP or ALTER.
--
-- Safety
-- ------
--   * One transaction; database guard as the other 2026-12 migrations.
--   * Needs 2026-12-05_case_access_limit and 2026-12-06c_access_limit_case_admin_target. Drift guard (md5 of the
--     whitespace-collapsed body, as above): et_case_access_ended 96ecd37fb4a3ad58f2df2a28d7a17a87 (2026-12-05) |
--     e8d4cc7f4c27bcaa829fab20e3fca113 (here); et_case_accesslimit_set 049f4657758f20e1ce69bcd35070e06f (2026-12-06c) |
--     365168ab212a760ef679c43f99574dc1 (here). Anything else stops with "Drift" and changes nothing.
--   * et_case_access_ended stays LANGUAGE sql STABLE with the same signature; it now also reads "UserMaster" by its
--     primary key (one index probe per call).
--   * Test: 2026-12-06d_access_limit_super_admin_never_ended.test.sql (new scratch database only).
--   * Rollback: 2026-12-06d_access_limit_super_admin_never_ended.down.sql (restores the previous bodies). Not run.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06d_access_limit_super_admin_never_ended.up.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the access limit super admin migration';
  END IF;
END $$;

DO $$
DECLARE
  h_end text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_access_ended(uuid, uuid)'));
  h_set text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_case_accesslimit_set(json, refcursor)'));
BEGIN
  IF h_end IS NULL OR h_set IS NULL THEN
    RAISE EXCEPTION 'et_case_access_ended / et_case_accesslimit_set do not exist; nothing was changed';
  END IF;
  IF h_end NOT IN ('96ecd37fb4a3ad58f2df2a28d7a17a87', 'e8d4cc7f4c27bcaa829fab20e3fca113') THEN
    RAISE EXCEPTION 'Drift: et_case_access_ended (md5 %) is neither the 2026-12-05 body nor this script''s own; nothing was changed', h_end;
  END IF;
  IF h_set NOT IN ('049f4657758f20e1ce69bcd35070e06f', '365168ab212a760ef679c43f99574dc1') THEN
    RAISE EXCEPTION 'Drift: et_case_accesslimit_set (md5 %) is neither the 2026-12-06c body nor this script''s own (apply 2026-12-06c first); nothing was changed', h_set;
  END IF;
END $$;

-- The ended rule: rows in the case, all passed, and the person is not a super admin.
CREATE OR REPLACE FUNCTION public.et_case_access_ended(p_userid uuid, p_caseid uuid) RETURNS boolean
LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT bool_and(t."dAccessEnd" IS NOT NULL AND t."dAccessEnd" <= now())
                     FROM public."TeamRelation" t
                    WHERE t."nUserid" = p_userid AND t."nCaseid" = p_caseid), false)
     AND NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_userid AND u."isAdmin" IS TRUE)
$fn$;

-- Sets or clears the end date of one person in one case. New: a super admin may clear a super-admin target.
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
