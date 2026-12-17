-- 2026-12-09b_teamsetup_changed_rows.up.sql
--
-- Why
-- ---
-- Found 2026-12-09 on etabella_tech_uuid: moving ONE person to another team (Admin, case, Teams) took about a minute on a
-- case with a running realtime session. et_admin_case_teamsetup receives the whole membership of the case and its
-- "update existing relations" statement rewrote EVERY member row of the case with the team it already had. Each
-- rewritten row fires the row triggers of "TeamRelation"; rt_entry_team_after (2026-10-08_realtime_entry) then runs
-- rt_entry_notify for each running session of the case, which checks rt_entry_eligible for every row of "UserMaster".
-- Measured case: 51 member rows x 1 running session x 1,062 users = about 54,000 checks for one move.
--
-- What
-- ----
--   Replaced (name, parameters and answers as before; the previous body copied, one condition added):
--     et_admin_case_teamsetup(json, refcursor)   previous body: 2026-12-08d_team_permission_override.up.sql
--       The "update existing relations" UPDATE gains   AND tr."nTeamid" IS DISTINCT FROM t."t"
--       so a member row is written only when its team changes. A row left alone had the same values before and after
--       the old UPDATE, so the stored data after a call is the same as before this script. What no longer happens for
--       an unchanged row: its row triggers (realtime entry notice, "last updated" time, replication capture).
--   Nothing else: no table, no column, no row, no other function. The removal (DELETE), the insert of new members,
--   the role choice, the individual and team permission changes and the recompute are untouched.
--   Not in this script: rt_entry_team_after still runs once per written row (one move = one row).
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s; a function replacement only.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Needs 2026-12-08d_team_permission_override first. Independent of 2026-12-09_team_side_description.
--   * Deletes nothing and overwrites no value.
--   * Test: 2026-12-09b_teamsetup_changed_rows.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-09b_teamsetup_changed_rows.down.sql (puts the previous body back; no data involved).
--
-- Drift guard
-- -----------
-- Before changing anything the script hashes the live body as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and
-- runs only when it is the previous body or this script's own (a second run changes nothing):
--   et_admin_case_teamsetup(json, refcursor)   previous dfa8415343e38db907ca4919cc0e7f08   own 32417f740ea6f5f8f36878942712a7fd
-- Anything else stops with "Drift".
-- Read-only check before applying (state must be 'previous'; 'already' = this script ran before):
--   SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g')))
--               WHEN '32417f740ea6f5f8f36878942712a7fd' THEN 'already' WHEN 'dfa8415343e38db907ca4919cc0e7f08' THEN 'previous' ELSE 'differs' END AS state
--     FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_admin_case_teamsetup(json, refcursor)');
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-09b_teamsetup_changed_rows.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the team setup changed-rows migration';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE live text;
BEGIN
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_admin_case_teamsetup(json, refcursor)');
  IF live IS NULL THEN
    RAISE EXCEPTION 'Drift: public.et_admin_case_teamsetup(json, refcursor) does not exist; nothing was changed';
  END IF;
  IF live <> 'dfa8415343e38db907ca4919cc0e7f08' AND live <> '32417f740ea6f5f8f36878942712a7fd' THEN
    RAISE EXCEPTION 'Drift: public.et_admin_case_teamsetup(json, refcursor) has md5 % (it must be the previous body or this script''s own body, see the header); nothing was changed', live;
  END IF;
END $$;

-- ---- et_admin_case_teamsetup, from 2026-12-08d_team_permission_override.up.sql, plus the changed-rows condition
CREATE OR REPLACE FUNCTION public.et_admin_case_teamsetup(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nMasterid        uuid;
    nCaseid          uuid;
    jUsers           jsonb;

    nRole_witness uuid;
    nRole_default uuid;
    aTouchU uuid[];
    aTouchP int[];
	
BEGIN
    nMasterid := (parameter ->> 'nMasterid')::uuid;
    nCaseid   := (parameter ->> 'nCaseid')::uuid;
    jUsers    := (parameter ->> 'jUsers')::jsonb;

	
nRole_witness := (select "nRoleid" from "RoleMaster" where "nSrno" = 3); -- 4

nRole_default := (select "nRoleid" from "RoleMaster" where "nSrno" = 2); -- 3
	
/*

select * from public.et_admin_case_teamsetup ('{"nCaseid":"7e377fca-5227-487f-a292-0b6187c7ef09","jUsers":"[{\"u\":\"b1812980-6984-49a1-8495-b65ba39a38d5\",\"t\":\"8f54d570-2612-4a9b-bc9b-d56fcf63ebce\"},{\"u\":\"556f6dc5-2ade-4892-b419-a758d6eb7d83\",\"t\":\"8f54d570-2612-4a9b-bc9b-d56fcf63ebce\"},{\"u\":\"9f8e3d90-f3e9-41a5-989f-35add81276ec\",\"t\":\"18d3c882-7a01-4e4f-b64a-a292881600fd\"},{\"u\":\"fb7e70b6-ce0a-4177-932b-f8216cbbfde4\",\"t\":\"1812ca17-4495-4665-9949-0432b1ce2845\"}]","nMasterid":"fb7e70b6-ce0a-4177-932b-f8216cbbfde4"}','r1');fetch all in "r1";

select CONCAT('[{"u":','"', "nUserid"::text, '"}]')::jsonb ,*from "TeamRelation"

select * From "RoleMaster"
*/

    -- 2026-12-06e (Task 27 I2, owner 2026-12-06): only a super admin may remove another Case Admin of the case (a
    -- TeamRelation row of the case with the Case Admin role, any cStatus) by leaving them out of jUsers. The test is the
    -- removal's own (the DELETE below), so it refuses exactly when that DELETE would remove such a row. A Case Admin who
    -- leaves themselves out, a move (only "nTeamid" changes) and every ordinary member are unchanged. Refused: one row
    -- { msg -1, value '...' } and nothing is written.
    IF NOT EXISTS (SELECT 1 FROM "UserMaster" sa WHERE sa."nUserid" = nMasterid AND sa."isAdmin" IS TRUE)
       AND EXISTS (SELECT 1 FROM "TeamRelation" ca
                    WHERE ca."nCaseid" = nCaseid
                      AND ca."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
                      AND ca."nUserid" IS DISTINCT FROM nMasterid
                      AND NOT (jUsers @> CONCAT('[{"u":"', ca."nUserid", '"}]')::jsonb)) THEN
        OPEN ref FOR SELECT -1 AS msg, 'A case admin cannot change or remove another case admin'::text AS value;
        RETURN ref;
    END IF;

    -- 2026-12-08b individual changes: this migration's per-case key first (before any row of the case is written), then
    -- the individual changes of the members this call removes (the predicate of the DELETE below) are marked
    -- inactive and logged 'cleared-removed'. The same for a person this call adds as a NEW member (no row in the
    -- case, an existing team): a change left active from an earlier membership does not come back.
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
    -- 2026-12-08c team default role: the teams this call names are held FOR SHARE (before any row of the case is
    -- written), so a team's default role cannot change between the two statements below that choose a new
    -- member's role.
    PERFORM 1 FROM "TeamMaster" lk
     WHERE lk."nCaseid" = nCaseid
       AND lk."nTeamid" IN (SELECT lt.t FROM jsonb_to_recordset(jUsers) AS lt(u uuid,t uuid))
     FOR SHARE OF lk;
    PERFORM public.et_user_overrides_clear(nCaseid,
              (SELECT array_agg(DISTINCT rm."nUserid") FROM "TeamRelation" rm
                WHERE rm."nCaseid" = nCaseid AND rm."nUserid" IS NOT NULL
                  AND NOT (jUsers @> CONCAT('[{"u":"', rm."nUserid", '"}]')::jsonb)),
              'cleared-removed', nMasterid);
    PERFORM public.et_user_overrides_clear(nCaseid,
              (SELECT array_agg(DISTINCT nw.u) FROM jsonb_to_recordset(jUsers) AS nw(u uuid,t uuid)
                 JOIN "TeamMaster" nt ON nt."nTeamid" = nw.t
                WHERE nw.u IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM "TeamRelation" mb WHERE mb."nCaseid" = nCaseid AND mb."nUserid" = nw.u)),
              'cleared-removed', nMasterid);

    -- 2026-12-08d team permission changes: for each person this call adds (new to the case) or moves (a row of theirs is
    -- on another team), the permissions with an active change on the team they go to or on a team they are on now (old
    -- and new team), as (person, permission) pairs; they are recomputed after the membership writes below. A person this
    -- call removes needs none (their rows go). Read before any row of the case is written (the key is held above).
    SELECT array_agg(x.u), array_agg(x.p) INTO aTouchU, aTouchP
      FROM (SELECT DISTINCT j.u, o."nPMid" AS p
              FROM jsonb_to_recordset(jUsers) AS j(u uuid,t uuid)
              JOIN public."TeamPermissionOverride" o
                ON o."nCaseid" = nCaseid AND o."bActive"
               AND (o."nTeamid" = j.t
                    OR o."nTeamid" IN (SELECT ot."nTeamid" FROM "TeamRelation" ot WHERE ot."nCaseid" = nCaseid AND ot."nUserid" = j.u))
             WHERE j.u IS NOT NULL
               AND (NOT EXISTS (SELECT 1 FROM "TeamRelation" mb WHERE mb."nCaseid" = nCaseid AND mb."nUserid" = j.u)
                    OR EXISTS (SELECT 1 FROM "TeamRelation" mv WHERE mv."nCaseid" = nCaseid AND mv."nUserid" = j.u
                                  AND mv."nTeamid" IS DISTINCT FROM j.t))) x;

    -- remove relations not in the incoming JSON
    -- DELETE FROM "TeamRelation"
    -- WHERE "nCaseid" = nCaseid
    --   AND NOT (jUsers @> CONCAT('[{"u":"', "nUserid", '"}]')::jsonb);

	WITH deleted AS (
	  DELETE FROM "TeamRelation" tr
	  WHERE tr."nCaseid" = nCaseid
		 AND NOT (jUsers @> CONCAT('[{"u":"', "nUserid", '"}]')::jsonb)
	  RETURNING tr."nCaseid", tr."nUserid"
	)
	DELETE FROM "UserPermission" up
	USING deleted d
	WHERE up."nCaseid" = d."nCaseid"
	  AND up."nUserid" = d."nUserid";

    -- update existing relations
    -- 2026-12-04 case roles (D4): a user already in the case only moves team. Their role and their UserPermission rows
    -- are not touched, whatever the team type (before: the role became Witness or Default User when the team type
    -- changed), and an "r" sent for them is ignored: roles change only through et_user_team_management.
    UPDATE "TeamRelation" tr
    SET
      "nTeamid" = t."t"
    FROM (
      SELECT
        tm."u"::uuid,
        tm."t"::uuid
      FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
    ) AS t
    WHERE tr."nCaseid" = nCaseid
      AND tr."nUserid" = t."u"
      -- 2026-12-09b: only a row whose team really changes is written. Before, every member row of the case was
      -- rewritten with the team it already had, and each rewrite fired the row triggers of "TeamRelation"
      -- (rt_entry_team_after: for each running session of the case, an entry check of every user).
      AND tr."nTeamid" IS DISTINCT FROM t."t";

			    -- grant bundle-view permission to any new users
			    -- INSERT INTO "UserPermission"("nCaseid","nPMid","nUserid")
			    -- SELECT
			    --   nCaseid,
			    --   15,
			    --   u
			    -- FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
			    -- WHERE NOT EXISTS (
			    --   SELECT 1 FROM "TeamRelation" tr
			    --   WHERE tr."nCaseid" = nCaseid
			    --     AND tr."nUserid" = tm.u
			    -- );

				-- 2026-12-04 case roles: hold the custom roles about to be given to new users (FOR SHARE) before the
				-- statements below validate them, so a concurrent remove (et_case_rolebuilder 'D': FOR UPDATE on the row,
				-- refused while the role has holders) cannot pass in between and leave a holder of a removed role. Default
				-- roles are never removed, so they are not held.
				PERFORM 1 FROM "RoleMaster" rm
				WHERE rm."nSrno" IS NULL
				  AND rm."nRoleid" IN (SELECT tm.r FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
				                        WHERE NOT EXISTS (SELECT 1 FROM "TeamRelation" tr
				                                           WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = tm.u))
				FOR SHARE OF rm;

				-- 2026-12-08c team default role: the same hold for a custom role that is a team's default role and is about
				-- to be given to a new member of that team.
				PERFORM 1 FROM "RoleMaster" rm
				WHERE rm."nSrno" IS NULL
				  AND rm."nRoleid" IN (SELECT dt."nDefaultRoleid" FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
				                        JOIN "TeamMaster" dt ON dt."nTeamid" = tm.t AND dt."nCaseid" = nCaseid
				                       WHERE NOT EXISTS (SELECT 1 FROM "TeamRelation" tr
				                                          WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = tm.u))
				FOR SHARE OF rm;

				-- 2026-12-04 case roles: a new member's role is r when it is valid in this case (a default role or an
				-- active custom role of the case), else Witness on a witness team, else Default User (as before when no r
				-- is sent); their denials are that role's denials IN THIS CASE (et_role_denials), not PermissionDefault.
				insert into "UserPermission" ("nPMid","nCaseid","nUserid")
				select d."nPMid",nCaseid,tm.u from jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
				left join "TeamMaster" team on team."nTeamid" = tm.t
				cross join lateral public.et_role_denials(nCaseid,
					CASE WHEN public.et_role_valid_for_case(tm.r, nCaseid) THEN tm.r
					     -- 2026-12-08c: no valid r: the team's default role when it is still valid for the case (et_team_default_role)
					     WHEN public.et_team_default_role(tm.t, nCaseid) IS NOT NULL THEN public.et_team_default_role(tm.t, nCaseid)
					     WHEN team."cFlag" = 'W' THEN nRole_witness ELSE nRole_default END) d
				where NOT EXISTS (
			      SELECT 1 FROM "TeamRelation" tr
			      WHERE tr."nCaseid" = nCaseid
			        AND tr."nUserid" = tm.u
			    );
	

-- select * from "RoleMaster"
    -- insert any remaining new relations
    INSERT INTO "TeamRelation"("nUserid","nTeamid","nCaseid","nRoleid")
    SELECT
      tm."u",
      tm."t",
      nCaseid,
      -- 2026-12-04 case roles: r when it is valid in this case, else as before (the same rule as UserPermission above)
      CASE WHEN public.et_role_valid_for_case(tm.r, nCaseid) THEN tm.r
           -- 2026-12-08c: no valid r: the team's default role when it is still valid for the case (et_team_default_role)
           WHEN public.et_team_default_role(tm.t, nCaseid) IS NOT NULL THEN public.et_team_default_role(tm.t, nCaseid)
           WHEN team."cFlag" = 'W' THEN nRole_witness ELSE nRole_default END
    FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
    JOIN "TeamMaster" team ON team."nTeamid" = tm.t
    WHERE NOT EXISTS (
      SELECT 1 FROM "TeamRelation" tr
      WHERE tr."nCaseid" = nCaseid
        AND tr."nUserid" = tm.u
    );

    -- 2026-12-08d team permission changes: the pairs collected above, per person, now that the memberships are written.
    PERFORM public.et_perm_recompute(nCaseid, ARRAY[g.u], g.p)
       FROM (SELECT x.u, array_agg(x.p) AS p FROM unnest(aTouchU, aTouchP) AS x(u, p) GROUP BY x.u) g;

    OPEN ref FOR
        SELECT 1 AS msg, "nCaseid", "cCasename", "cCaseno"
        FROM "CaseMaster"
        WHERE "nCaseid" = nCaseid;
    RETURN ref;
END;
$function$;

-- The body just loaded must be this script's own (a changed file stops here and nothing is kept).
DO $$
DECLARE live text;
BEGIN
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_admin_case_teamsetup(json, refcursor)');
  IF live IS DISTINCT FROM '32417f740ea6f5f8f36878942712a7fd' THEN
    RAISE EXCEPTION 'Hash check: public.et_admin_case_teamsetup(json, refcursor) has md5 % after loading, expected 32417f740ea6f5f8f36878942712a7fd; nothing was changed', live;
  END IF;
END $$;

COMMIT;
