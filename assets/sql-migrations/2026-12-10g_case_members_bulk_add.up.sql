-- 2026-12-10g_case_members_bulk_add.up.sql
--
-- Case Users tab: Import and Export users (owner, 2026-12-10).
--
-- What it adds
-- ------------
--   * Table public."CaseMemberImportLog": one row per real import (never per dry run): case, caller, the request id the
--     browser made for this import, the file name, the number of rows and of people added, and the answer rows (jRows).
--     Append-only: no function of this script changes or removes a row of it.
--   * et_case_members_bulk_add(parameter json, ref refcursor): adds people to a case from an import file. INSERT ONLY:
--     it never removes, moves or changes a membership, a role, a permission row or an individual change.
--       Input  { nCaseid, nMasterid, bSuper, bDryRun, cRequestId, cFile, jRows: [{ n, e, t, r, a, x }] }
--              n = the sheet row number; e = email; t = team name; r = case role name (blank = the team's rule);
--              a = access end as stored (coreapi converts the typed day); x = 'invalid_date' when coreapi could not read
--              the typed day or it has passed. 1 .. 500 rows.
--       Output one row per input row, in input order: { msg 1, n, e, nUserid, cName, cTeam, cRole, cStatus, bReplay }.
--              cStatus: ready (dry run) / added, already_member, duplicate_row, account_not_found, account_ambiguous,
--              account_inactive, invalid_email, team_not_found, team_ambiguous, role_not_found, role_ambiguous,
--              role_not_allowed, limit_not_allowed, invalid_date, old_changes. The first failing check, in this order:
--              invalid_email, duplicate_row, account_not_found, account_ambiguous, account_inactive, already_member,
--              team_not_found, team_ambiguous, role_not_found, role_ambiguous, role_not_allowed, limit_not_allowed,
--              invalid_date, old_changes.
--       Refused: one row { msg -1, value }. 'Invalid request': no case, caller or request id, or jRows is not a list of
--              1 .. 500 objects with a number n. 'Not allowed': the case does not exist; the caller is neither a super
--              admin nor an active Case Admin of the case (et_case_role_allowed); a caller who is not a super admin and
--              whose access to the case has ended (et_case_access_ended); the request id was used by another case or
--              caller. Super admin = "UserMaster"."isAdmin" of the caller; the bSuper flag of the request is not trusted.
--       Rules (the same as Add user, et_admin_case_teamsetup 2026-12-09b, for a NEW member):
--         - account: lower(trim(email)) equal (et_checkemail); active = "cStatus" 'A' (et_signin);
--         - team: lower(trim(name)) among the teams of THIS case only;
--         - role: blank = the team's default role when still valid for the case (et_team_default_role), else Witness on
--           a witness team ('W'), else Default User; typed = lower(trim(name)) among the roles valid for the case
--           (et_role_valid_for_case);
--         - role_not_allowed (D1): the role is Case Admin, or a role based on Case Admin, and the caller is not a super
--           admin;
--         - limit_not_allowed: an access end for a super admin;
--         - already_member: any "TeamRelation" row of the person in the case, any status (nothing is written for them);
--         - old_changes (D6): the person has an active individual change in the case ("UserPermissionOverride" or
--           "UserCatalogueOverride") or left-over "UserPermission" rows of the case from an earlier membership. Add user
--           handles those people; this function never touches such rows.
--         - added: one "TeamRelation" row (cStatus 'A', the access end), the role's denials as "UserPermission" rows
--           (et_role_denials), then et_perm_recompute for the permissions with an active team change on that team, as
--           2026-12-09b does. et_perm_recompute only touches the new member's own rows written by this same call.
--       Real run: the per-case key of 2026-12-08b (pg_advisory_xact_lock(hashtextextended('et_user_perm:' || case, 0)),
--       the same as Add user, Move, Remove), the case's teams and custom roles held FOR SHARE, then the request id is
--       checked again (a retry that waited for the key gets the stored answer). Dry run: no key, nothing written.
--       Replay: a request id already logged for this case and caller gives the stored rows with bReplay true, for a dry
--       run too, and writes nothing.
--   * et_case_members_export(parameter json, ref refcursor): { nCaseid, nMasterid, bSuper } -> one row per active
--     membership ("cStatus" 'A') of the case: { msg 1, cFname, cLname, cEmail, cTeam, cRole, dAccessEnd, nChanges },
--     ordered by team name, last name, first name, email. nChanges = active "UserPermissionOverride" plus active
--     "UserCatalogueOverride" rows of the person in the case. No other column of "UserMaster". The same refusals.
--
-- Safety
-- ------
--   * One transaction; the database guard of the other 2026-11/12 migrations: etabella_tech_uuid only, unless the session
--     setting etabella.expected_database names another database (the scratch test sets it).
--   * Purely additive: CREATE TABLE IF NOT EXISTS, CREATE UNIQUE INDEX IF NOT EXISTS, CREATE OR REPLACE FUNCTION of two NEW
--     names. No existing table, row or function is changed. The two bodies contain no DELETE, UPDATE, TRUNCATE, DROP or
--     ALTER.
--   * Release order: after the case access limit (2026-12-05 .. 2026-12-06g: "TeamRelation"."dAccessEnd",
--     et_case_access_ended), 2026-12-08b .. 2026-12-08d (et_role_denials, et_team_default_role, et_perm_recompute,
--     "UserPermissionOverride", "TeamPermissionOverride") and 2026-12-10f ("UserCatalogueOverride"). It refuses otherwise.
--   * Drift guard: each of the two functions must be missing (first run, or again after the rollback: then the log table
--     may only be missing or have exactly this script's columns) or have this script's own body (a second run changes
--     nothing). Anything else stops with "Drift". Body hash = md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))).
--       et_case_members_bulk_add(json, refcursor)   9e3da31801768ff5718c0e5eea07dd20
--       et_case_members_export(json, refcursor)     c522ce40181a41ea126893a58b7e5980
--   * Test: 2026-12-10g_case_members_bulk_add.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-10g_case_members_bulk_add.down.sql. It removes the two functions only and KEEPS the log table and
--     its rows (removing them deletes audit rows and needs the owner's approval).
-- Read-only check before applying ('ready' = first run, or again after the rollback; 'applied' = ran before;
-- 'refuse' = see the guard):
--   SELECT CASE WHEN count(p.oid) = 0 AND (to_regclass('public."CaseMemberImportLog"') IS NULL OR o.own) THEN 'ready'
--               WHEN count(p.oid) = 2 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) AND o.own
--               THEN 'applied' ELSE 'refuse' END AS verdict
--     FROM (VALUES ('public.et_case_members_bulk_add(json, refcursor)', '9e3da31801768ff5718c0e5eea07dd20'),
--                  ('public.et_case_members_export(json, refcursor)',   'c522ce40181a41ea126893a58b7e5980')) f(sig, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig)
--    CROSS JOIN (SELECT COALESCE((SELECT string_agg(column_name || ' ' || data_type || CASE WHEN is_nullable = 'NO' THEN ' NN' ELSE '' END, ', ' ORDER BY ordinal_position)
--                                   FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'CaseMemberImportLog')
--                                = 'nLogid uuid NN, nCaseid uuid NN, nMasterid uuid NN, cRequestId uuid NN, cFile text, nRows integer NN, nAdded integer NN, jRows jsonb NN, dCreateDt timestamp with time zone NN', false) AS own) o
--    GROUP BY o.own;
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-10g_case_members_bulk_add.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';

-- Guards (see the header). They run before anything is created; a refusal leaves the database as it was.
DO $$
DECLARE
  n_own int; n_any int; own_cols boolean;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  IF to_regclass('public."TeamRelation"') IS NULL OR to_regclass('public."TeamMaster"') IS NULL
     OR to_regclass('public."RoleMaster"') IS NULL OR to_regclass('public."CaseRole"') IS NULL
     OR to_regclass('public."CaseMaster"') IS NULL OR to_regclass('public."UserMaster"') IS NULL
     OR to_regclass('public."UserPermission"') IS NULL OR to_regclass('public."UserPermissionOverride"') IS NULL
     OR to_regclass('public."TeamPermissionOverride"') IS NULL OR to_regclass('public."UserCatalogueOverride"') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation'
                       AND column_name = 'dAccessEnd' AND data_type = 'timestamp with time zone')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamMaster'
                       AND column_name = 'nDefaultRoleid')
     OR to_regprocedure('public.et_case_role_allowed(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_case_access_ended(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_team_default_role(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_base(uuid)') IS NULL
     OR to_regprocedure('public.et_perm_recompute(uuid, uuid[], integer[])') IS NULL THEN
    RAISE EXCEPTION 'Drift: a prerequisite is missing (apply the case access limit, 2026-12-08b .. 2026-12-08d and 2026-12-10f first); nothing was changed';
  END IF;
  own_cols := COALESCE((SELECT string_agg(column_name || ' ' || data_type || CASE WHEN is_nullable = 'NO' THEN ' NN' ELSE '' END, ', ' ORDER BY ordinal_position)
                          FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'CaseMemberImportLog')
                       = 'nLogid uuid NN, nCaseid uuid NN, nMasterid uuid NN, cRequestId uuid NN, cFile text, nRows integer NN, nAdded integer NN, jRows jsonb NN, dCreateDt timestamp with time zone NN', false);
  SELECT count(p.oid),
         count(p.oid) FILTER (WHERE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own)
    INTO n_any, n_own
    FROM (VALUES ('public.et_case_members_bulk_add(json, refcursor)', '9e3da31801768ff5718c0e5eea07dd20'),
                 ('public.et_case_members_export(json, refcursor)',   'c522ce40181a41ea126893a58b7e5980')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
  IF n_any = 0 THEN
    IF to_regclass('public."CaseMemberImportLog"') IS NOT NULL AND NOT own_cols THEN
      RAISE EXCEPTION 'Drift: a table "CaseMemberImportLog" with other columns exists (someone else''s table); nothing was changed';
    END IF;
  ELSIF NOT (n_any = 2 AND n_own = 2 AND own_cols) THEN
    RAISE EXCEPTION 'Drift: % of the two functions exist, % with this script''s body (see the header); nothing was changed', n_any, n_own;
  END IF;
END $$;

-- One row per real import. Append-only.
CREATE TABLE IF NOT EXISTS public."CaseMemberImportLog" (
  "nLogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL,
  "nMasterid" uuid NOT NULL,
  "cRequestId" uuid NOT NULL,
  "cFile" text,
  "nRows" int NOT NULL,
  "nAdded" int NOT NULL,
  "jRows" jsonb NOT NULL,
  "dCreateDt" timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS case_member_import_request_uq ON public."CaseMemberImportLog" ("cRequestId");

-- Import (see the header).
CREATE OR REPLACE FUNCTION public.et_case_members_bulk_add(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  c_ca CONSTANT uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  c_ws CONSTANT text := E' \t\r\n' || chr(160);
  v_case uuid; v_actor uuid; v_req uuid; v_dry boolean; v_file text; v_rows jsonb;
  v_super boolean; v_replay boolean := false; v_out jsonb := '[]'; v_added int := 0;
  v_du uuid; v_wi uuid; v_seen text[] := '{}';
  r record; v_log record;
  v_n int; v_e text; v_t text; v_r text; v_ra text; v_rx text; v_a timestamptz; v_bad_date boolean;
  v_user uuid; v_admin boolean; v_ustatus text; v_name text; v_cnt int;
  v_team uuid; v_tname text; v_tflag text; v_role uuid; v_rname text; v_status text; v_pms int[]; v_ins int;
BEGIN
  BEGIN
    v_case  := NULLIF(btrim(parameter->>'nCaseid'), '')::uuid;
    v_actor := NULLIF(btrim(parameter->>'nMasterid'), '')::uuid;
    v_req   := NULLIF(btrim(parameter->>'cRequestId'), '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN
    OPEN ref FOR SELECT -1 AS msg, 'Invalid request'::text AS value;
    RETURN ref;
  END;
  v_dry  := COALESCE((parameter->>'bDryRun')::boolean, false);
  v_file := NULLIF(btrim(parameter->>'cFile'), '');
  -- coreapi's DbService sends every j... key as JSON text (QueryBuilderService.setNullValues): the list or its text.
  BEGIN
    v_rows := CASE WHEN json_typeof(parameter->'jRows') = 'string' THEN (parameter->>'jRows')::jsonb
                   ELSE (parameter->'jRows')::jsonb END;
  EXCEPTION WHEN invalid_text_representation THEN
    v_rows := NULL;
  END;
  IF v_case IS NULL OR v_actor IS NULL OR v_req IS NULL OR v_rows IS NULL OR jsonb_typeof(v_rows) <> 'array'
     OR jsonb_array_length(v_rows) NOT BETWEEN 1 AND 500
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_rows) e
                 WHERE jsonb_typeof(e) <> 'object' OR jsonb_typeof(e->'n') IS DISTINCT FROM 'number') THEN
    OPEN ref FOR SELECT -1 AS msg, 'Invalid request'::text AS value;
    RETURN ref;
  END IF;

  v_super := EXISTS (SELECT 1 FROM public."UserMaster" m WHERE m."nUserid" = v_actor AND m."isAdmin" IS TRUE);
  IF NOT EXISTS (SELECT 1 FROM public."CaseMaster" cm WHERE cm."nCaseid" = v_case)
     OR NOT public.et_case_role_allowed(v_actor, v_case)
     OR (NOT v_super AND public.et_case_access_ended(v_actor, v_case)) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;

  SELECT l."nCaseid", l."nMasterid", l."jRows" INTO v_log FROM public."CaseMemberImportLog" l WHERE l."cRequestId" = v_req;
  IF NOT FOUND AND NOT v_dry THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
    SELECT l."nCaseid", l."nMasterid", l."jRows" INTO v_log FROM public."CaseMemberImportLog" l WHERE l."cRequestId" = v_req;
  END IF;
  IF FOUND THEN
    IF v_log."nCaseid" IS DISTINCT FROM v_case OR v_log."nMasterid" IS DISTINCT FROM v_actor THEN
      OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
      RETURN ref;
    END IF;
    v_out := v_log."jRows";
    v_replay := true;
  ELSE
    IF NOT v_dry THEN
      PERFORM 1 FROM public."TeamMaster" lt WHERE lt."nCaseid" = v_case FOR SHARE OF lt;
      PERFORM 1 FROM public."RoleMaster" lr
        WHERE lr."nSrno" IS NULL AND public.et_role_valid_for_case(lr."nRoleid", v_case) FOR SHARE OF lr;
    END IF;
    v_du := (SELECT rm."nRoleid" FROM public."RoleMaster" rm WHERE rm."nSrno" = 2);
    v_wi := (SELECT rm."nRoleid" FROM public."RoleMaster" rm WHERE rm."nSrno" = 3);

    FOR r IN SELECT x.j, x.o FROM jsonb_array_elements(v_rows) WITH ORDINALITY x(j, o) ORDER BY x.o LOOP
      v_n := (r.j->>'n')::numeric::int;
      v_e := btrim(COALESCE(r.j->>'e', ''), c_ws);
      v_t := NULLIF(btrim(COALESCE(r.j->>'t', ''), c_ws), '');
      v_r := NULLIF(btrim(COALESCE(r.j->>'r', ''), c_ws), '');
      v_ra := NULLIF(btrim(COALESCE(r.j->>'a', ''), c_ws), '');
      v_rx := NULLIF(btrim(COALESCE(r.j->>'x', ''), c_ws), '');
      v_a := NULL; v_bad_date := v_rx IS NOT NULL;
      IF v_ra IS NOT NULL AND NOT v_bad_date THEN
        BEGIN
          v_a := v_ra::timestamptz;
          v_bad_date := v_a <= now();
        EXCEPTION WHEN OTHERS THEN
          v_a := NULL; v_bad_date := true;
        END;
      END IF;
      v_user := NULL; v_admin := NULL; v_ustatus := NULL; v_name := NULL;
      v_team := NULL; v_tname := v_t; v_tflag := NULL; v_role := NULL; v_rname := v_r; v_status := NULL;

      IF v_e !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
        v_status := 'invalid_email';
      ELSIF lower(v_e) = ANY (v_seen) THEN
        v_status := 'duplicate_row';
      ELSE
        v_seen := v_seen || lower(v_e);
        SELECT count(*) INTO v_cnt FROM public."UserMaster" m WHERE lower(btrim(m."cEmail")) = lower(v_e);
        IF v_cnt = 0 THEN
          v_status := 'account_not_found';
        ELSIF v_cnt > 1 THEN
          v_status := 'account_ambiguous';
        ELSE
          SELECT m."nUserid", m."isAdmin" IS TRUE, m."cStatus", NULLIF(concat_ws(' ', m."cFname", m."cLname"), '')
            INTO v_user, v_admin, v_ustatus, v_name
            FROM public."UserMaster" m WHERE lower(btrim(m."cEmail")) = lower(v_e);
          IF v_ustatus IS DISTINCT FROM 'A' THEN
            v_status := 'account_inactive';
          ELSIF EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = v_case AND tr."nUserid" = v_user) THEN
            v_status := 'already_member';
          END IF;
        END IF;
      END IF;

      IF v_status IS NULL THEN
        SELECT count(*) INTO v_cnt FROM public."TeamMaster" tm
         WHERE tm."nCaseid" = v_case AND v_t IS NOT NULL AND lower(btrim(tm."cTeamname", c_ws)) = lower(v_t);
        IF v_cnt = 0 THEN
          v_status := 'team_not_found';
        ELSIF v_cnt > 1 THEN
          v_status := 'team_ambiguous';
        ELSE
          SELECT tm."nTeamid", tm."cTeamname", tm."cFlag" INTO v_team, v_tname, v_tflag
            FROM public."TeamMaster" tm WHERE tm."nCaseid" = v_case AND lower(btrim(tm."cTeamname", c_ws)) = lower(v_t);
          IF v_r IS NULL THEN
            v_role := COALESCE(public.et_team_default_role(v_team, v_case), CASE WHEN v_tflag = 'W' THEN v_wi ELSE v_du END);
          ELSE
            SELECT count(*) INTO v_cnt FROM public."RoleMaster" rm
             WHERE lower(btrim(rm."cRole", c_ws)) = lower(v_r) AND public.et_role_valid_for_case(rm."nRoleid", v_case);
            IF v_cnt = 0 THEN
              v_status := 'role_not_found';
            ELSIF v_cnt > 1 THEN
              v_status := 'role_ambiguous';
            ELSE
              SELECT rm."nRoleid" INTO v_role FROM public."RoleMaster" rm
               WHERE lower(btrim(rm."cRole", c_ws)) = lower(v_r) AND public.et_role_valid_for_case(rm."nRoleid", v_case);
            END IF;
          END IF;
          IF v_role IS NOT NULL THEN
            v_rname := (SELECT rm."cRole" FROM public."RoleMaster" rm WHERE rm."nRoleid" = v_role);
          END IF;
        END IF;
      END IF;

      IF v_status IS NULL THEN
        IF NOT v_super AND (v_role = c_ca OR public.et_role_base(v_role) IS NOT DISTINCT FROM c_ca) THEN
          v_status := 'role_not_allowed';
        ELSIF v_admin AND (v_ra IS NOT NULL OR v_rx IS NOT NULL) THEN
          v_status := 'limit_not_allowed';
        ELSIF v_bad_date THEN
          v_status := 'invalid_date';
        ELSIF EXISTS (SELECT 1 FROM public."UserPermissionOverride" o WHERE o."nCaseid" = v_case AND o."nUserid" = v_user AND o."bActive")
           OR EXISTS (SELECT 1 FROM public."UserCatalogueOverride" o WHERE o."nCaseid" = v_case AND o."nUserid" = v_user AND o."bActive")
           OR EXISTS (SELECT 1 FROM public."UserPermission" p WHERE p."nCaseid" = v_case AND p."nUserid" = v_user) THEN
          v_status := 'old_changes';
        ELSIF v_dry THEN
          v_status := 'ready';
        ELSE
          INSERT INTO public."TeamRelation" ("nUserid", "nTeamid", "nCaseid", "nRoleid", "cStatus", "dAccessEnd")
          SELECT v_user, v_team, v_case, v_role, 'A', v_a
           WHERE NOT EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = v_case AND tr."nUserid" = v_user);
          GET DIAGNOSTICS v_ins = ROW_COUNT;
          IF v_ins = 0 THEN
            v_status := 'already_member';
          ELSE
            INSERT INTO public."UserPermission" ("nPMid", "nCaseid", "nUserid", "dCreateDt")
            SELECT DISTINCT d."nPMid", v_case, v_user, now() FROM public.et_role_denials(v_case, v_role) d;
            SELECT array_agg(DISTINCT o."nPMid") INTO v_pms FROM public."TeamPermissionOverride" o
             WHERE o."nCaseid" = v_case AND o."nTeamid" = v_team AND o."bActive";
            IF v_pms IS NOT NULL THEN
              PERFORM public.et_perm_recompute(v_case, ARRAY[v_user], v_pms);
            END IF;
            v_status := 'added';
            v_added := v_added + 1;
          END IF;
        END IF;
      END IF;

      v_out := v_out || jsonb_build_array(jsonb_build_object('msg', 1, 'n', v_n, 'e', v_e, 'nUserid', v_user, 'cName', v_name,
                                                             'cTeam', v_tname, 'cRole', v_rname, 'cStatus', v_status));
    END LOOP;

    IF NOT v_dry THEN
      INSERT INTO public."CaseMemberImportLog" ("nCaseid", "nMasterid", "cRequestId", "cFile", "nRows", "nAdded", "jRows")
      VALUES (v_case, v_actor, v_req, v_file, jsonb_array_length(v_rows), v_added, v_out);
    END IF;
  END IF;

  OPEN ref FOR
    SELECT (x.j->>'msg')::int AS msg, (x.j->>'n')::int AS n, x.j->>'e' AS e, (x.j->>'nUserid')::uuid AS "nUserid",
           x.j->>'cName' AS "cName", x.j->>'cTeam' AS "cTeam", x.j->>'cRole' AS "cRole", x.j->>'cStatus' AS "cStatus",
           v_replay AS "bReplay"
      FROM jsonb_array_elements(v_out) WITH ORDINALITY x(j, o)
     ORDER BY x.o;
  RETURN ref;
END
$fn$;

-- Export (see the header).
CREATE OR REPLACE FUNCTION public.et_case_members_export(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_case uuid; v_actor uuid; v_super boolean;
BEGIN
  BEGIN
    v_case  := NULLIF(btrim(parameter->>'nCaseid'), '')::uuid;
    v_actor := NULLIF(btrim(parameter->>'nMasterid'), '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN
    OPEN ref FOR SELECT -1 AS msg, 'Invalid request'::text AS value;
    RETURN ref;
  END;
  IF v_case IS NULL OR v_actor IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Invalid request'::text AS value;
    RETURN ref;
  END IF;
  v_super := EXISTS (SELECT 1 FROM public."UserMaster" m WHERE m."nUserid" = v_actor AND m."isAdmin" IS TRUE);
  IF NOT EXISTS (SELECT 1 FROM public."CaseMaster" cm WHERE cm."nCaseid" = v_case)
     OR NOT public.et_case_role_allowed(v_actor, v_case)
     OR (NOT v_super AND public.et_case_access_ended(v_actor, v_case)) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, u."cFname", u."cLname", u."cEmail", tm."cTeamname" AS "cTeam", rm."cRole", tr."dAccessEnd",
           ((SELECT count(*) FROM public."UserPermissionOverride" o
              WHERE o."nCaseid" = tr."nCaseid" AND o."nUserid" = tr."nUserid" AND o."bActive")
            + (SELECT count(*) FROM public."UserCatalogueOverride" o
              WHERE o."nCaseid" = tr."nCaseid" AND o."nUserid" = tr."nUserid" AND o."bActive"))::int AS "nChanges"
      FROM public."TeamRelation" tr
      JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid"
      LEFT JOIN public."TeamMaster" tm ON tm."nTeamid" = tr."nTeamid"
      LEFT JOIN public."RoleMaster" rm ON rm."nRoleid" = tr."nRoleid"
     WHERE tr."nCaseid" = v_case AND tr."cStatus" = 'A'
     ORDER BY tm."cTeamname", u."cLname", u."cFname", u."cEmail";
  RETURN ref;
END
$fn$;

-- After-check: both functions have this script's body and the log table has its columns; else everything is rolled back.
DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n
    FROM (VALUES ('public.et_case_members_bulk_add(json, refcursor)', '9e3da31801768ff5718c0e5eea07dd20'),
                 ('public.et_case_members_export(json, refcursor)',   'c522ce40181a41ea126893a58b7e5980')) f(sig, own)
    JOIN pg_proc p ON p.oid = to_regprocedure(f.sig)
   WHERE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own;
  IF n <> 2 THEN
    RAISE EXCEPTION 'After-check failed: % of the two functions have this script''s body; rolled back', n;
  END IF;
  IF COALESCE((SELECT string_agg(column_name || ' ' || data_type || CASE WHEN is_nullable = 'NO' THEN ' NN' ELSE '' END, ', ' ORDER BY ordinal_position)
                 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'CaseMemberImportLog')
              <> 'nLogid uuid NN, nCaseid uuid NN, nMasterid uuid NN, cRequestId uuid NN, cFile text, nRows integer NN, nAdded integer NN, jRows jsonb NN, dCreateDt timestamp with time zone NN', true) THEN
    RAISE EXCEPTION 'After-check failed: "CaseMemberImportLog" does not have this script''s columns; rolled back';
  END IF;
END $$;

COMMIT;
