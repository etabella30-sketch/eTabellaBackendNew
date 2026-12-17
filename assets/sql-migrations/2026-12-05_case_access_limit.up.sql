-- 2026-12-05_case_access_limit.up.sql
--
-- !! RELEASE ORDER: apply this migration BEFORE deploying any back-end app built from this branch. coreapi's activity
-- !! feed and notifications queries call public.et_case_access_ended(); without it they fail. realtime-server depends
-- !! on it too, and harder: without the function no non-admin can join or fetch a live session, session lists come back
-- !! empty, session/entry-status answers 503 for everyone, and live mark sync stops. The migration is additive and safe
-- !! to apply ahead of the code.
-- !! BEFORE APPLYING ON PRODUCTION: "TeamRelation" carries SymmetricDS triggers in the 2026-10-02 schema dump. Check
-- !! (read-only) whether a SymmetricDS engine is live; if one is, a target node without "dAccessEnd" can stall the channel.
--
-- Why
-- ---
-- Owner, 2026-12-04 (spec docs/superpowers/specs/2026-12-04-case-access-limit-design.md): an administrator must be able
-- to give a person an END DATE for one case. Once the date has passed the person is "ended" in that case: the API
-- gate (a later change) refuses their requests for it, the dashboard shows it greyed, and Realtime stops letting them
-- in. Per case, not per account. This script only lays the data and the procedures; nothing refuses anybody until the
-- gate is released, and at release no row has an end date.
--
-- What
-- ----
--   * public."TeamRelation"."dAccessEnd" timestamptz, nullable, no default (NULL = no limit). A person may have several
--     TeamRelation rows in one case (one per team); the limit is written to all of them.
--   * THE ENDED RULE, in one place: public.et_case_access_ended(p_userid uuid, p_caseid uuid) boolean, STABLE. True when
--     the person has at least one TeamRelation row in the case AND every one of those rows has "dAccessEnd" NOT NULL and
--     <= now() (the end moment itself counts as ended). No row, any open row, or a NULL argument: false (never NULL).
--     Every function below, and rt_entry_eligible, calls it; application code may call it from plain SQL.
--   * Five procedures, all (parameter json, ref refcursor) RETURNS refcursor, one cursor, rows as named:
--       et_admin_userlist        in nMasterid, cSearch?, cFilter? ('all' | 'ended' | 'disabled'; anything else = all),
--                                pageNumber? (default 1), pageSize? (default 50, at most 100; 0, negative, text or too big a
--                                number read as the defaults). Super admin: one row { msg 1, value 'Users', nTotal,
--                                nPageNumber, nPageSize, jRows }. jRows[] = { nUserid, cFname, cLname, cEmail, cProfile,
--                                nTZid, cStatus, isAdmin, dLastlogindt, dCreateDt, nCases, nEnded, jCases } ordered by
--                                cFname, cLname, nUserid. jCases[] = { nCaseid, cCasename, cCaseno, nTeamid, cTeamname,
--                                nRoleid, cRole, cStatus, dAccessEnd, bEnded }, one entry per TeamRelation row in a case
--                                that exists in CaseMaster (a person with two teams in one case has two entries and
--                                nCases 1), ordered by case name; bEnded is the person's state in that case
--                                (et_case_access_ended), the same on every row of the case. nCases = distinct cases,
--                                nEnded = how many of them are ended. A person with no case is listed (0, 0, []). jRows and
--                                jCases are '[]', never NULL. cSearch matches cFname, cLname, "cFname cLname" and cEmail,
--                                case-insensitively, as text (% and _ are ordinary characters). cFilter 'ended' = ended in
--                                at least one case; 'disabled' = "cStatus" not exactly 'A' (NULL included, the rule
--                                et_pm_enforcement_list uses). Anyone else: { msg -1, value 'Not allowed' }.
--       et_case_accesslimit_list in nMasterid, nCaseid. One row { msg 1, jRows }, jRows[] = { nUserid, dAccessEnd,
--                                bEnded, bAdmin (the member is a super admin: UserMaster.isAdmin IS TRUE, false with no
--                                UserMaster row) }, one entry per member of the case (distinct nUserid); dAccessEnd is NULL when any
--                                of the person's rows has no end, else the latest end (so bEnded = date passed). Caller
--                                not a super admin and not a case admin of the case whose own access has not ended:
--                                { msg -1, value 'Not allowed' }.
--       et_case_accesslimit_set  in nMasterid, nCaseid, nUserid, dAccessEnd (a JSON string holding a timestamp, or JSON
--                                null to clear; a missing key is refused). Refusals, in this order, each { msg -1, value }
--                                and each writing nothing: 'Not allowed' (caller rule as in the list); 'Not a member' (no
--                                TeamRelation row for the target in the case); 'Super admin cannot be limited';
--                                'Cannot limit yourself'; 'Invalid date' (anything that is not JSON null and not a string
--                                that casts to a finite timestamptz). Otherwise "dAccessEnd" is written on every row of the
--                                person in that case (a past date is allowed and ends access now) and the reply is
--                                { msg 1, value 'Updated', dAccessEnd }.
--       et_user_endedcases       in nMasterid. One row { msg 1, jRows }, jRows[] = { nCaseid, cCasename, cCaseno,
--                                dAccessEnd } for each case where the caller is ended (dAccessEnd = the latest end of the
--                                caller's rows there), ordered by case name; a super admin and a person who is ended
--                                nowhere get [].
--       et_case_access_state     in nUserid, nCaseid. One row { bMember boolean, bEnded boolean }. For the test and for
--                                completeness; the server gate calls et_case_access_ended directly.
--   * Replaced under a hash guard: rt_entry_eligible(uuid, uuid) (Realtime entry). Its body from
--     2026-10-08_realtime_entry.up.sql, with "AND NOT public.et_case_access_ended(p_user, r.nCaseid)" on the membership
--     branch and on the assignment branch (decision D8: an ended membership also ends assigned sessions). Super admins
--     are not limited. Nothing else changes. The triggers that call it are untouched.
--
-- Rows
-- ----
-- This script deletes and changes no existing row: ALTER TABLE ... ADD COLUMN (nullable, no default: existing rows read
-- NULL, no rewrite) and CREATE OR REPLACE FUNCTION. No DELETE, UPDATE, TRUNCATE or DROP. At run time only
-- et_case_accesslimit_set writes: "dAccessEnd" on the given person's rows in the given case.
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * ADD COLUMN takes a short ACCESS EXCLUSIVE lock on "TeamRelation" (lock_timeout 5s; metadata only, no table rewrite).
--   * Open check before release, read only: whether the SymmetricDS triggers on "TeamRelation" are attached in the live
--     database; they serialise a fixed column list and would not carry the new column (owner decides).
--   * The trigger rt_entry_team_after fires on every TeamRelation update and re-evaluates Realtime entry notices; setting
--     a limit fires it, which is wanted now that rt_entry_eligible honours the limit.
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was.
--   * Test: 2026-12-05_case_access_limit.test.sql (new, empty etabella_scratch_acl_* database only).
--   * Rollback: 2026-12-05_case_access_limit.down.sql (restores the 2026-10-08 body of rt_entry_eligible, drops the six
--     new functions and the column: every limit that was set is lost, see that file).
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes the live body of rt_entry_eligible(uuid, uuid) as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) (as 2026-12-04c_permission_enforce.up.sql does) and runs only when
-- it is one of:
--   f0eddd92ad935de68125876e624814e7  the body of 2026-10-08_realtime_entry.up.sql (first run; no later migration
--                                     replaces it)
--   af60cdb4388927e6dc697367c7a73529  this script's own body below (a second run changes nothing)
-- Anything else (a hand edit, a later migration's version) stops with "Drift", and a missing function stops too.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-05_case_access_limit.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the case access limit migration';
  END IF;
  IF to_regclass('public."TeamRelation"') IS NULL OR to_regclass('public."UserMaster"') IS NULL
     OR to_regclass('public."CaseMaster"') IS NULL OR to_regclass('public."TeamMaster"') IS NULL
     OR to_regclass('public."RoleMaster"') IS NULL THEN
    RAISE EXCEPTION 'The case access limit migration needs TeamRelation, UserMaster, CaseMaster, TeamMaster and RoleMaster';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation'
                AND column_name = 'dAccessEnd' AND data_type <> 'timestamp with time zone') THEN
    RAISE EXCEPTION 'TeamRelation."dAccessEnd" already exists with another type; nothing was changed';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE live text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                       WHERE p.oid = to_regprocedure('public.rt_entry_eligible(uuid, uuid)'));
BEGIN
  IF live IS NULL THEN
    RAISE EXCEPTION 'rt_entry_eligible(uuid, uuid) does not exist; nothing was changed';
  ELSIF live NOT IN ('f0eddd92ad935de68125876e624814e7', 'af60cdb4388927e6dc697367c7a73529') THEN
    RAISE EXCEPTION 'Drift: the live body of rt_entry_eligible (md5 %) is neither the 2026-10-08 body nor this script''s own; nothing was changed', live;
  END IF;
END $$;

-- The column. Only after the check, so a second run adds nothing.
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation' AND column_name = 'dAccessEnd') THEN
    EXECUTE 'ALTER TABLE public."TeamRelation" ADD COLUMN "dAccessEnd" timestamptz';
  END IF;
END $$;

-- The ended rule (see the header). now() is the transaction's start, so the end moment itself counts as ended.
CREATE OR REPLACE FUNCTION public.et_case_access_ended(p_userid uuid, p_caseid uuid) RETURNS boolean
LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT bool_and(t."dAccessEnd" IS NOT NULL AND t."dAccessEnd" <= now())
                     FROM public."TeamRelation" t
                    WHERE t."nUserid" = p_userid AND t."nCaseid" = p_caseid), false)
$fn$;

-- { bMember, bEnded } for one person in one case.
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

-- The caller's own ended cases. A super admin is never ended.
CREATE OR REPLACE FUNCTION public.et_user_endedcases(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid; v_super boolean;
BEGIN
  BEGIN v_actor := NULLIF(parameter->>'nMasterid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL; END;
  v_super := EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin" IS TRUE);
  OPEN ref FOR
    SELECT 1 AS msg,
           COALESCE((SELECT jsonb_agg(jsonb_build_object('nCaseid', x."nCaseid", 'cCasename', c."cCasename",
                                                         'cCaseno', c."cCaseno", 'dAccessEnd', x.d)
                                      ORDER BY c."cCasename", x."nCaseid")
                       FROM (SELECT t."nCaseid", max(t."dAccessEnd") AS d
                               FROM public."TeamRelation" t
                              WHERE t."nUserid" = v_actor
                              GROUP BY t."nCaseid") x
                       JOIN public."CaseMaster" c ON c."nCaseid" = x."nCaseid"
                      WHERE NOT v_super AND public.et_case_access_ended(v_actor, x."nCaseid")), '[]'::jsonb) AS "jRows";
  RETURN ref;
END $fn$;

-- Super admin: the people list for /admin/users (paged, searchable, filterable), with each person's cases.
CREATE OR REPLACE FUNCTION public.et_admin_userlist(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_search text; v_pat text; v_filter text; v_page int; v_size int; v_total int; v_rows jsonb;
BEGIN
  BEGIN v_actor := NULLIF(parameter->>'nMasterid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL; END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin" IS TRUE) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;

  v_search := btrim(COALESCE(parameter->>'cSearch', ''));
  -- % and _ typed by the caller are ordinary characters: escape \, % and _ for ILIKE.
  v_pat := CASE WHEN v_search = '' THEN NULL ELSE '%' || regexp_replace(v_search, '([\\%_])', '\\\1', 'g') || '%' END;
  v_filter := lower(btrim(COALESCE(parameter->>'cFilter', '')));
  IF v_filter NOT IN ('ended', 'disabled') THEN v_filter := 'all'; END IF;
  BEGIN v_page := COALESCE(NULLIF(btrim(parameter->>'pageNumber'), '')::int, 1); EXCEPTION WHEN OTHERS THEN v_page := 1; END;
  IF v_page < 1 THEN v_page := 1; END IF;
  BEGIN v_size := COALESCE(NULLIF(btrim(parameter->>'pageSize'), '')::int, 50); EXCEPTION WHEN OTHERS THEN v_size := 50; END;
  IF v_size < 1 THEN v_size := 50; END IF;
  IF v_size > 100 THEN v_size := 100; END IF;

  WITH f AS (
    SELECT u.* FROM public."UserMaster" u
     WHERE (v_pat IS NULL
            OR u."cFname" ILIKE v_pat OR u."cLname" ILIKE v_pat OR u."cEmail" ILIKE v_pat
            OR (COALESCE(u."cFname", '') || ' ' || COALESCE(u."cLname", '')) ILIKE v_pat)
       AND (v_filter <> 'disabled' OR u."cStatus" IS DISTINCT FROM 'A')
       AND (v_filter <> 'ended' OR EXISTS (
              SELECT 1 FROM (SELECT DISTINCT t."nCaseid" FROM public."TeamRelation" t
                               JOIN public."CaseMaster" c ON c."nCaseid" = t."nCaseid"
                              WHERE t."nUserid" = u."nUserid") d
               WHERE public.et_case_access_ended(u."nUserid", d."nCaseid")))
  ), pg AS (
    SELECT f.* FROM f ORDER BY f."cFname", f."cLname", f."nUserid" LIMIT v_size OFFSET ((v_page - 1)::bigint * v_size)
  )
  SELECT (SELECT count(*) FROM f)::int,
         COALESCE((SELECT jsonb_agg(jsonb_build_object(
                     'nUserid', p."nUserid", 'cFname', p."cFname", 'cLname', p."cLname", 'cEmail', p."cEmail",
                     'cProfile', p."cProfile", 'nTZid', p."nTZid", 'cStatus', p."cStatus",
                     'isAdmin', COALESCE(p."isAdmin", false), 'dLastlogindt', p."dLastlogindt", 'dCreateDt', p."dCreateDt",
                     'nCases', (SELECT count(DISTINCT t."nCaseid") FROM public."TeamRelation" t
                                  JOIN public."CaseMaster" c ON c."nCaseid" = t."nCaseid" WHERE t."nUserid" = p."nUserid")::int,
                     'nEnded', (SELECT count(*) FROM (SELECT DISTINCT t."nCaseid" FROM public."TeamRelation" t
                                                        JOIN public."CaseMaster" c ON c."nCaseid" = t."nCaseid"
                                                       WHERE t."nUserid" = p."nUserid") d
                                 WHERE public.et_case_access_ended(p."nUserid", d."nCaseid"))::int,
                     'jCases', COALESCE((SELECT jsonb_agg(jsonb_build_object(
                                   'nCaseid', c."nCaseid", 'cCasename', c."cCasename", 'cCaseno', c."cCaseno",
                                   'nTeamid', t."nTeamid", 'cTeamname', tm."cTeamname", 'nRoleid', t."nRoleid", 'cRole', r."cRole",
                                   'cStatus', t."cStatus", 'dAccessEnd', t."dAccessEnd",
                                   'bEnded', public.et_case_access_ended(p."nUserid", c."nCaseid"))
                                   ORDER BY c."cCasename", c."nCaseid", tm."cTeamname", t."nTRid")
                                   FROM public."TeamRelation" t
                                   JOIN public."CaseMaster" c ON c."nCaseid" = t."nCaseid"
                                   LEFT JOIN public."TeamMaster" tm ON tm."nTeamid" = t."nTeamid"
                                   LEFT JOIN public."RoleMaster" r ON r."nRoleid" = t."nRoleid"
                                  WHERE t."nUserid" = p."nUserid"), '[]'::jsonb))
                   ORDER BY p."cFname", p."cLname", p."nUserid") FROM pg p), '[]'::jsonb)
    INTO v_total, v_rows;

  OPEN ref FOR
    SELECT 1 AS msg, 'Users'::text AS value, v_total AS "nTotal", v_page AS "nPageNumber", v_size AS "nPageSize", v_rows AS "jRows";
  RETURN ref;
END $fn$;

-- Realtime entry: the 2026-10-08 body with the ended exclusion on the membership branch and on the assignment branch
-- (D8). Super admins are not limited. Nothing else changes.
CREATE OR REPLACE FUNCTION public.rt_entry_eligible(p_session uuid,p_user uuid) RETURNS boolean
LANGUAGE sql STABLE AS $$
 SELECT EXISTS (SELECT 1 FROM public."RSessionMaster" r JOIN public."UserMaster" u ON u."nUserid"=p_user
 WHERE r."nSesid"=p_session AND r."dDelDt" IS NULL AND
   (u."isAdmin" IS TRUE
    OR (EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid"=r."nCaseid" AND t."nUserid"=p_user AND t."cStatus"='A')
        AND NOT public.et_case_access_ended(p_user, r."nCaseid"))
    OR (EXISTS (SELECT 1 FROM public."RSessionDetail" d WHERE d."nSesid"=r."nSesid" AND d."nUserid"=p_user AND d."dDelDt" IS NULL)
        AND NOT public.et_case_access_ended(p_user, r."nCaseid"))))
$$;
COMMIT;
