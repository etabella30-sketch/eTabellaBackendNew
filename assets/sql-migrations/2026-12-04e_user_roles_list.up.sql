-- 2026-12-04e_user_roles_list.up.sql
--
-- Why
-- ---
-- Owner decision D5, 2026-12-04: the admin "Roles & permissions" page is the global home of roles (super admin only). Next
-- to the global roles it shows a table "users with their roles": one row per person per case, with search and filters,
-- where the super admin can change a person's role in a case. This script adds the one read-only function that table
-- reads. Changing a role goes through the existing team-setup/userbuilder route (et_user_team_management), not here.
--
-- Design
-- ------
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
-- What
-- ----
--   New function (the only object this script creates):
--     et_global_userroles(json, refcursor)   in { nMasterid, cSearch, nRoleid, nCaseid, pageNumber, pageSize }.
--         One row back:
--           { msg 1, value 'Users', nTotal int (rows matching the filters, all pages), nPageNumber int, nPageSize int
--             (the page actually used, after the default and the cap), jRows jsonb array of
--             { nUserid, cFname, cLname, cEmail, bSuperAdmin, cUserStatus ('enabled' | 'disabled'), nCaseid, cCasename,
--               cCaseno, nTeamid, cTeamname, nRoleid, cRole, cRoleKind ('default' | 'global' | 'case' | null) } }
--         Refusals (one row { msg -1, value }): 'Not allowed' (checked first); 'Invalid request' (nRoleid or nCaseid not
--         a uuid; pageNumber or pageSize not a whole number of at most 9 digits, or below 1). An empty string or a
--         missing key means "no filter" / "the default".
--
-- Rows
-- ----
-- This script deletes and changes no row and creates no table: it only creates one function. The function writes nothing.
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: A (2026-12-04_case_roles), B (2026-12-04b_role_team_independent), C (2026-12-04c_permission_enforce),
--     D (2026-12-04d_global_roles), then this script. It reads "GlobalRole" (D) and "CaseRole" (A) and refuses to run
--     while either table is missing. Roll back in reverse: this script's rollback first (D's rollback refuses while this
--     function reads "GlobalRole": its release-order check).
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was.
--   * Test: 2026-12-04e_user_roles_list.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-04e_user_roles_list.down.sql (drops this one function, only when its body is this script's own).
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes the live body of et_global_userroles(json, refcursor), if there is one, as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) (as A, B, C and D do) and runs only when the function is missing
-- (first run) or has this script's own body (a second run changes nothing):
--   function                                   this script's own
--   et_global_userroles(json, refcursor)       8bb0f0b482288af6e208eb60f8278a95
-- Anything else (a hand edit, a function of that name made by someone else, a later migration's version) stops with
-- "Drift". The hash was computed from this file's text (the text between the $fn$ quotes; every run of space, tab, CR,
-- LF, VT or FF becomes one space; leading / trailing spaces trimmed; md5 of the UTF-8 bytes) and checked after loading it.
-- Read-only check before applying (state must be missing; already = this script ran before):
--   SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = '8bb0f0b482288af6e208eb60f8278a95' THEN 'already'
--               ELSE 'differs' END AS state
--     FROM (SELECT to_regprocedure('public.et_global_userroles(json, refcursor)') AS oid) f
--     LEFT JOIN pg_proc p ON p.oid = f.oid;
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-04e_user_roles_list.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the user roles list migration';
  END IF;
  IF to_regclass('public."CaseRole"') IS NULL OR to_regclass('public."GlobalRole"') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-04_case_roles, 2026-12-04b_role_team_independent, 2026-12-04c_permission_enforce and 2026-12-04d_global_roles first';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE live text;
BEGIN
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_global_userroles(json, refcursor)');
  IF live IS NOT NULL AND live <> '8bb0f0b482288af6e208eb60f8278a95' THEN
    RAISE EXCEPTION 'Drift: et_global_userroles(json, refcursor) has md5 % (it must be missing or this script''s own body, see the header); nothing was changed', live;
  END IF;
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

COMMIT;
