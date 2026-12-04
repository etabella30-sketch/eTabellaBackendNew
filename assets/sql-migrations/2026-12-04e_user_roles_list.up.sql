-- 2026-12-04e_user_roles_list.up.sql
--
-- Why
-- ---
-- Owner decision D5, 2026-12-04: the admin "Roles & permissions" page is the global home of roles (super admin only). Next
-- to the global roles it shows a table "users with their roles": one row per person per case, with search and filters,
-- where the super admin can change a person's role in a case. This script adds the two functions behind that table: the
-- read-only list, and the role change of one person in one case. The role change has its own narrow function (controller
-- ruling, task 14b follow-up 1) instead of the team-setup/userbuilder route (et_user_team_management): that route also
-- rewrites profile fields, reports success for a refused role and does not check that the person is in the case.
--
-- Design: the list (et_global_userroles)
-- --------------------------------------
--   * One row per person per case with an ACTIVE membership: a TeamRelation row with "cStatus" 'A', of a user that
--     exists in UserMaster, in a case that exists in CaseMaster. Inactive memberships, rows of deleted users and rows of
--     deleted cases are not listed. A person with several active rows in one case (legacy data) is listed once, with the
--     most recently changed row ("dModifyDt" DESC NULLS LAST, then "nTRid"); the role and team filters and the output use
--     that row.
--   * Disabled accounts are listed, with "cUserStatus" 'disabled' (UserMaster."cStatus" anything but exactly 'A', NULL
--     included: the rule of 2026-12-04c / 2026-12-04d). Enabled = 'enabled'.
--   * Super admins' own memberships are listed too, flagged "bSuperAdmin" true: the table lists memberships, and hiding
--     some would make a person missing from a case look like a data error. (The role counts of 2026-12-04c / d leave
--     super admins out because a role never limits them; the front end can say so next to the flag.)
--   * Role kind: 'default' (RoleMaster."nSrno" set, the five legacy roles), 'global' (a row in "GlobalRole", 2026-12-04d),
--     'case' (a row in "CaseRole", 2026-12-04_case_roles); NULL for a membership without a role or with a role that is
--     none of these (legacy data).
--   * Filters, all optional and combined with AND: cSearch (trimmed; a case-insensitive substring of "first last" name
--     or of the email; matched with strpos, so % and _ are plain characters; no dynamic SQL), nRoleid, nCaseid.
--   * Order (stable): lower(first name), lower(last name), lower(email), user id, lower(case name), case id.
--   * Paging: pageNumber (1-based, default 1), pageSize (default 50, capped at 100 here as well as in coreapi). The total
--     is returned with every page, so a page past the end still reports it.
--   * Super admin only: the function itself checks UserMaster."isAdmin" of nMasterid (as 2026-12-04d's functions do);
--     anyone else, and a missing or malformed nMasterid, gets one row { msg -1, value 'Not allowed' }.
--   * Read only: declared STABLE, so PostgreSQL itself refuses any write inside it.
--
-- Design: the role change (et_global_userrole_set)
-- ------------------------------------------------
--   * It changes the role of ONE person in ONE case and nothing else about the person: no profile field, no team, no
--     status, no date, no other case, no other person.
--   * Super admin only, checked from the database exactly as the list does ('Not allowed', checked first, nothing echoed).
--   * The person must be in the case as the list shows it: the user exists in UserMaster, the case in CaseMaster, and
--     the user has at least one ACTIVE TeamRelation row in the case. Else 'User not in case' (an inactive-only member
--     is not in the case).
--   * The role must be valid in the case: et_role_valid_for_case (2026-12-04_case_roles, replaced by 2026-12-04d): an
--     active default role, an active global role, or an active case role OF THIS CASE. Else 'Invalid role' (a case role
--     of another case, a removed role, a legacy role, an unknown id). Checked before "same role", so a person's own
--     legacy or removed role is 'Invalid role' too.
--   * Same role: when every TeamRelation row of the person in the case (inactive rows included) already holds the role,
--     the reply is 'Same role' and nothing is written (no permission reset).
--   * The change is what 2026-12-04b's et_user_team_management does for the role part of a role change, with the same
--     helpers: the person's TeamRelation rows in the case get the new "nRoleid" (team, status and "dModifyDt" untouched),
--     then the person's UserPermission rows in the case are deleted and replaced by et_role_denials(case, new role).
--     So the person's per-user permission exceptions in that case are RESET to the new role's set, the same as today's
--     role change (the front end says so in its confirm). No other UserPermission row is touched.
--   * Inactive rows follow the role as well (et_user_team_management updates all of a person's rows in the case too).
--     UserPermission is one set per person per case, so the person has one role per case: 2026-12-04d's apply rewrites
--     the UserPermission of every TeamRelation row holding a role, inactive rows included, so an inactive row left on the
--     old role would let a later apply of the old role change this person's permissions; and et_pm_user_statusmanage
--     (re-)activates all of a person's rows in a case, which would bring a stale role back. The rows' status is not
--     changed. Trade-off: a row made inactive together with its role (et_pm_role_statusmanage) now holds the new role,
--     so re-activating the OLD role does not re-activate it.
--   * nPreviousRoleid: the role of the active row the list shows (the most recently changed one), so the front end can
--     say "from X to Y"; NULL for a membership without a role.
--   * Locks, in this order: the global roles key hashtextextended('et_global_roles', 0) SHARED, then the case's key of
--     et_case_rolebuilder (hashtextextended('et_case_rolebuilder:' || case, 0)), exactly as 2026-12-04d's case-level
--     writers (et_case_seed_default_roles, et_case_rolebuilder) take them; then the role's RoleMaster row FOR SHARE when
--     it is a custom role ("nSrno" NULL), as et_user_team_management does (a concurrent remove cannot pass in between);
--     then the person's TeamRelation rows in the case FOR UPDATE. Every check is a separate statement after the locks.
--     So no global role change or apply (2026-12-04d, the global key EXCLUSIVE) and no case role change, seed or role
--     toggle of that case runs meanwhile, and two changes of the same person in the same case run one after the other.
--   * Nothing is logged: "GlobalRoleLog" (2026-12-04d) records global role changes only.
--
-- What
-- ----
--   New functions (the only objects this script creates):
--     et_global_userroles(json, refcursor)   in { nMasterid, cSearch, nRoleid, nCaseid, pageNumber, pageSize }.
--         One row back:
--           { msg 1, value 'Users', nTotal int (rows matching the filters, all pages), nPageNumber int, nPageSize int
--             (the page actually used, after the default and the cap), jRows jsonb array of
--             { nUserid, cFname, cLname, cEmail, bSuperAdmin, cUserStatus ('enabled' | 'disabled'), nCaseid, cCasename,
--               cCaseno, nTeamid, cTeamname, nRoleid, cRole, cRoleKind ('default' | 'global' | 'case' | null) } }
--         Refusals (one row { msg -1, value }): 'Not allowed' (checked first); 'Invalid request' (nRoleid or nCaseid not
--         a uuid; pageNumber or pageSize not a whole number of at most 9 digits, or below 1). An empty string or a
--         missing key means "no filter" / "the default".
--     et_global_userrole_set(json, refcursor)   in { nMasterid, nUserid, nCaseid, nRoleid }, all required.
--         One row back, always these six columns:
--           { msg 1, value 'Updated', nUserid, nCaseid, nRoleid (the new role), nPreviousRoleid }
--         Refusals (msg -1; nothing written), in this order:
--           'Not allowed'       every id null;
--           'Invalid request'   an id missing, empty, null or not a uuid; every id null;
--           'User not in case'  the ids echoed, nPreviousRoleid null;
--           'Invalid role'      the ids echoed, nPreviousRoleid the person's current role;
--           'Same role'         the ids echoed, nPreviousRoleid the person's current role (= nRoleid).
--
-- Rows
-- ----
-- This script deletes and changes no row and creates no table: it only creates two functions. et_global_userroles
-- writes nothing. et_global_userrole_set, when it is CALLED (coreapi POST permission/userrole, super admin), updates
-- TeamRelation."nRoleid" of one person in one case and replaces that person's UserPermission rows in that case (see the
-- design: the person's per-user exceptions in that case are reset to the new role's set).
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: A (2026-12-04_case_roles), B (2026-12-04b_role_team_independent), C (2026-12-04c_permission_enforce),
--     D (2026-12-04d_global_roles), then this script. It reads "GlobalRole" (D) and "CaseRole" (A) and calls
--     et_role_valid_for_case and et_role_denials (A, replaced by D), and refuses to run while any of them is missing.
--     Roll back in reverse: this script's rollback first (D's rollback refuses while these functions are here: its
--     release-order check).
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was.
--   * Test: 2026-12-04e_user_roles_list.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-04e_user_roles_list.down.sql (drops these two functions, only when both bodies are this
--     script's own).
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes the live body of each function, if there is one, as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) (as A, B, C and D do) and runs only when each function is missing
-- (first run) or has this script's own body (a second run changes nothing):
--   function                                   this script's own
--   et_global_userroles(json, refcursor)       8bb0f0b482288af6e208eb60f8278a95
--   et_global_userrole_set(json, refcursor)    020eb9e091dba956fb4d19204ea67e5e
-- Anything else (a hand edit, a function of that name made by someone else, a later migration's version) stops with
-- "Drift". The hashes were computed from this file's text (the text between the $fn$ quotes; every run of space, tab,
-- CR, LF, VT or FF becomes one space; leading / trailing spaces trimmed; md5 of the UTF-8 bytes) and checked after
-- loading it.
-- Read-only check before applying (state must be missing for both; already = this script ran before):
--   SELECT f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own THEN 'already'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('public.et_global_userroles(json, refcursor)', '8bb0f0b482288af6e208eb60f8278a95'),
--                  ('public.et_global_userrole_set(json, refcursor)', '020eb9e091dba956fb4d19204ea67e5e')) f(sig, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-04e_user_roles_list.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the user roles list migration';
  END IF;
  IF to_regclass('public."CaseRole"') IS NULL OR to_regclass('public."GlobalRole"') IS NULL
     OR to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NULL OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-04_case_roles, 2026-12-04b_role_team_independent, 2026-12-04c_permission_enforce and 2026-12-04d_global_roles first';
  END IF;
END $$;

-- Drift guard (see the header): each function missing or with this script's own body.
DO $$
DECLARE f record; live text;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('public.et_global_userroles(json, refcursor)', '8bb0f0b482288af6e208eb60f8278a95'),
      ('public.et_global_userrole_set(json, refcursor)', '020eb9e091dba956fb4d19204ea67e5e')) v(sig, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS NOT NULL AND live <> f.own THEN
      RAISE EXCEPTION 'Drift: % has md5 % (it must be missing or this script''s own body, see the header); nothing was changed', f.sig, live;
    END IF;
  END LOOP;
END $$;

-- New: the users-with-roles list of the global Roles page (super admin, read only). See the header for the row.
CREATE OR REPLACE FUNCTION public.et_global_userroles(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql STABLE AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_case uuid; v_ok boolean := true;
  v_search text := btrim(COALESCE(parameter->>'cSearch', ''));
  v_pn text := btrim(COALESCE(parameter->>'pageNumber', ''));
  v_ps text := btrim(COALESCE(parameter->>'pageSize', ''));
  v_page int := 1; v_size int := 50;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;

  BEGIN
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  -- Whole numbers only, checked as text before any cast (no cast can fail), at most 9 digits (no int overflow).
  IF v_pn <> '' THEN
    IF v_pn !~ '^[0-9]{1,9}$' THEN
      v_ok := false;
    ELSE
      v_page := v_pn::int;
      IF v_page < 1 THEN v_ok := false; END IF;
    END IF;
  END IF;
  IF v_ps <> '' THEN
    IF v_ps !~ '^[0-9]{1,9}$' THEN
      v_ok := false;
    ELSE
      v_size := v_ps::int;
      IF v_size < 1 THEN v_ok := false; END IF;
      v_size := LEAST(v_size, 100);
    END IF;
  END IF;
  IF NOT v_ok THEN
    OPEN ref FOR SELECT -1 AS msg, 'Invalid request'::text AS value;
    RETURN ref;
  END IF;

  OPEN ref FOR
    WITH m AS (
      -- One membership per person per case: an active row; the most recently changed one when a person has several
      -- active rows in the case. The user and the case must exist (the joins below).
      SELECT DISTINCT ON (tr."nUserid", tr."nCaseid") tr."nUserid", tr."nCaseid", tr."nTeamid", tr."nRoleid"
        FROM public."TeamRelation" tr
       WHERE tr."cStatus" = 'A' AND (v_case IS NULL OR tr."nCaseid" = v_case)
       ORDER BY tr."nUserid", tr."nCaseid", tr."dModifyDt" DESC NULLS LAST, tr."nTRid"
    ), f AS (
      SELECT u."nUserid", u."cFname", u."cLname", u."cEmail", (u."isAdmin" IS TRUE) AS "bSuperAdmin",
             CASE WHEN u."cStatus" = 'A' THEN 'enabled' ELSE 'disabled' END AS "cUserStatus",
             c."nCaseid", c."cCasename", c."cCaseno", m."nTeamid", t."cTeamname", m."nRoleid", r."cRole",
             CASE WHEN r."nSrno" IS NOT NULL THEN 'default'
                  WHEN EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = m."nRoleid") THEN 'global'
                  WHEN EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = m."nRoleid") THEN 'case'
             END AS "cRoleKind"
        FROM m
        JOIN public."UserMaster" u ON u."nUserid" = m."nUserid"
        JOIN public."CaseMaster" c ON c."nCaseid" = m."nCaseid"
        LEFT JOIN public."TeamMaster" t ON t."nTeamid" = m."nTeamid"
        LEFT JOIN public."RoleMaster" r ON r."nRoleid" = m."nRoleid"
       WHERE (v_role IS NULL OR m."nRoleid" = v_role)
         AND (v_search = ''
              OR strpos(lower(concat_ws(' ', u."cFname", u."cLname")), lower(v_search)) > 0
              OR strpos(lower(COALESCE(u."cEmail", '')), lower(v_search)) > 0)
    ), o AS (
      SELECT f.*, row_number() OVER (ORDER BY lower(COALESCE(f."cFname", '')), lower(COALESCE(f."cLname", '')),
                                              lower(COALESCE(f."cEmail", '')), f."nUserid",
                                              lower(COALESCE(f."cCasename", '')), f."nCaseid") AS n_order
        FROM f
    )
    SELECT 1 AS msg, 'Users'::text AS value, (SELECT count(*) FROM o)::int AS "nTotal",
           v_page AS "nPageNumber", v_size AS "nPageSize",
           COALESCE((SELECT jsonb_agg(to_jsonb(pg) - 'n_order' ORDER BY pg.n_order)
                       FROM (SELECT * FROM o
                              WHERE o.n_order > (v_page - 1)::bigint * v_size
                              ORDER BY o.n_order
                              LIMIT v_size) pg), '[]'::jsonb) AS "jRows";
  RETURN ref;
END $fn$;

-- New: change one person's role in one case from the global Roles page (super admin). See the header.
CREATE OR REPLACE FUNCTION public.et_global_userrole_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_user uuid; v_case uuid; v_role uuid; v_ok boolean := true;
  o_msg int := -1; o_value text; o_user uuid; o_case uuid; o_role uuid; o_prev uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" a WHERE a."nUserid" = v_actor AND a."isAdmin") THEN
    o_value := 'Not allowed';
  ELSE
    BEGIN
      v_user := NULLIF(parameter->>'nUserid', '')::uuid;
      v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
      v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
    END;
    IF NOT v_ok OR v_user IS NULL OR v_case IS NULL OR v_role IS NULL THEN
      o_value := 'Invalid request';
    ELSE
      o_user := v_user; o_case := v_case; o_role := v_role;
      -- The keys of 2026-12-04d's case-level writers, in their order: no global role change or apply (global key held
      -- exclusively there), and no case role change, seed or role toggle of this case, runs until this one ends.
      PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
      PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
      -- As et_user_team_management: a custom role is held FOR SHARE, so a concurrent remove cannot pass in between.
      PERFORM 1 FROM public."RoleMaster" rm WHERE rm."nRoleid" = v_role AND rm."nSrno" IS NULL FOR SHARE;
      -- The person's rows in the case: one change of this person in this case at a time.
      PERFORM 1 FROM public."TeamRelation" lk WHERE lk."nCaseid" = v_case AND lk."nUserid" = v_user FOR UPDATE;
      -- Every check below is its own statement, after the locks: it reads the rows as a concurrent change left them.
      IF NOT EXISTS (SELECT 1 FROM public."TeamRelation" m
                       JOIN public."UserMaster" mu ON mu."nUserid" = m."nUserid"
                       JOIN public."CaseMaster" mc ON mc."nCaseid" = m."nCaseid"
                      WHERE m."nCaseid" = v_case AND m."nUserid" = v_user AND m."cStatus" = 'A') THEN
        o_value := 'User not in case';
      ELSE
        -- The role the list shows: the most recently changed active row's.
        SELECT pr."nRoleid" INTO o_prev
          FROM public."TeamRelation" pr
         WHERE pr."nCaseid" = v_case AND pr."nUserid" = v_user AND pr."cStatus" = 'A'
         ORDER BY pr."dModifyDt" DESC NULLS LAST, pr."nTRid"
         LIMIT 1;
        IF NOT public.et_role_valid_for_case(v_role, v_case) THEN
          o_value := 'Invalid role';
        ELSIF NOT EXISTS (SELECT 1 FROM public."TeamRelation" sr
                           WHERE sr."nCaseid" = v_case AND sr."nUserid" = v_user AND sr."nRoleid" IS DISTINCT FROM v_role) THEN
          o_value := 'Same role';
        ELSE
          -- The role part of et_user_team_management's role change: every row of the person in the case (inactive rows
          -- too: one role per person per case) gets the role; then their UserPermission rows of the case are replaced
          -- by the new role's denials in this case (per-user exceptions reset).
          UPDATE public."TeamRelation" t SET "nRoleid" = v_role WHERE t."nCaseid" = v_case AND t."nUserid" = v_user;
          DELETE FROM public."UserPermission" up WHERE up."nUserid" = v_user AND up."nCaseid" = v_case;
          INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid")
            SELECT v_case, d."nPMid", v_user FROM public.et_role_denials(v_case, v_role) d;
          o_msg := 1;
          o_value := 'Updated';
        END IF;
      END IF;
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, o_user AS "nUserid", o_case AS "nCaseid", o_role AS "nRoleid",
                      o_prev AS "nPreviousRoleid";
  RETURN ref;
END $fn$;

COMMIT;
