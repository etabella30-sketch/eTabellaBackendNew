-- 2026-12-04b_role_team_independent.down.sql
--
-- Rollback of 2026-12-04b_role_team_independent.up.sql. Roll back the matching coreapi and front end first. Roll this
-- back BEFORE 2026-12-04_case_roles: the bodies being removed call that migration's et_role_* functions (the restored
-- ones do not).
--
-- What it does
--   Restores the seven previous bodies, copied verbatim (LF line ends, as committed) from sp-audit/sp/public/<name>.sql:
--   et_admin_case_teamsetup, et_user_team_management, et_pm_get_case_permission, et_admin_case_assignedusers,
--   et_admin_insertupdate_case, et_pm_role_modules, et_pm_update_modules.
-- What it does NOT do
--   * It deletes and changes no row and drops nothing; migration A's table and functions stay.
--   * Consequence (behaviour, not data): after the rollback a team move through assignteam swaps the role to Witness or
--     Default User again when the team type changes; userbuilder without nRoleid sets the role to NULL again, and a
--     role change seeds from PermissionDefault again (a custom role gets no denial); casepermission and assignedusers
--     lose nRoleid, nBaseRoleid and b; rolemodules and updatemodule accept a role of another case again; a new case is
--     again seeded for any RoleMaster row that has PermissionDefault rows.
--
-- Safety: one transaction; the same database guard as the up script. Drift guard: before changing anything the script
-- hashes the live body of each of the seven functions as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), by exact
-- signature, and runs only when every one is the body the up script wrote (see its header):
--   et_admin_case_teamsetup(json, refcursor)     b0535075594745ab010d538a5f24b5a6
--   et_user_team_management(json, refcursor)     94200b626528f40ce5cf909b7a69a92a
--   et_pm_get_case_permission(json, refcursor)   0cdcf5373567b60c125415a1a77b92a0
--   et_admin_case_assignedusers(json, refcursor) 5415b5930b7a3ade04496738937ec893
--   et_admin_insertupdate_case(json, refcursor)  dfe3dbb34a59fef49b69fbbc46bade3f
--   et_pm_role_modules(json, refcursor)          f97c638e361d3ee5fe5f6eb9ba2b0e7d
--   et_pm_update_modules(json, refcursor)        ed9935ac3879be9443d47089d26f9420
-- Any other body (a later migration's version, a hand edit) or a missing function stops with "Drift" and nothing is
-- changed, so the rollback never puts an sp-audit body over a version it did not write.
-- Run (only after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-04b_role_team_independent.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE bad text;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the role / team rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own bodies of the seven functions.
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (1, 'et_admin_case_teamsetup(json, refcursor)',     'b0535075594745ab010d538a5f24b5a6'),
              (2, 'et_user_team_management(json, refcursor)',     '94200b626528f40ce5cf909b7a69a92a'),
              (3, 'et_pm_get_case_permission(json, refcursor)',   '0cdcf5373567b60c125415a1a77b92a0'),
              (4, 'et_admin_case_assignedusers(json, refcursor)', '5415b5930b7a3ade04496738937ec893'),
              (5, 'et_admin_insertupdate_case(json, refcursor)',  'dfe3dbb34a59fef49b69fbbc46bade3f'),
              (6, 'et_pm_role_modules(json, refcursor)',          'f97c638e361d3ee5fe5f6eb9ba2b0e7d'),
              (7, 'et_pm_update_modules(json, refcursor)',        'ed9935ac3879be9443d47089d26f9420')
            ) t(n, fn, own)) v
   WHERE v.live IS DISTINCT FROM v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the body 2026-12-04b_role_team_independent.up.sql wrote, see the header); nothing was changed', bad;
  END IF;
END $$;

-- ---- from sp-audit/sp/public/et_admin_case_teamsetup.sql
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
    UPDATE "TeamRelation" tr
    SET
      "nTeamid" = t."t",
      "nRoleid" = t."r"
    FROM (
      SELECT
        tm."u"::uuid,
        tm."t"::uuid,
        CASE
          WHEN team."cFlag" = team1."cFlag" THEN tr."nRoleid"
          WHEN team."cFlag" = 'W'      THEN nRole_witness
          ELSE nRole_default
        END AS r
      FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
      LEFT JOIN "TeamMaster"    team  ON team."nTeamid" = tm.t
      LEFT JOIN "TeamRelation"  tr    ON tr."nCaseid" = nCaseid AND tr."nUserid" = tm.u
      LEFT JOIN "TeamMaster"    team1 ON team1."nTeamid" = tr."nTeamid"
    ) AS t
    WHERE tr."nCaseid" = nCaseid
      AND tr."nUserid" = t."u";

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

				insert into "UserPermission" ("nPMid","nCaseid","nUserid")
				select "nPMid",nCaseid,tm.u from "PermissionDefault" r ,jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
				left join "TeamMaster" team on team."nTeamid" = tm.t
				where "bStatus" = false and NOT EXISTS (
			      SELECT 1 FROM "TeamRelation" tr
			      WHERE tr."nCaseid" = nCaseid
			        AND tr."nUserid" = tm.u
			    ) and "nRoleid" =  CASE WHEN team."cFlag" = 'W' THEN nRole_witness ELSE nRole_default END;
	

-- select * from "RoleMaster"
    -- insert any remaining new relations
    INSERT INTO "TeamRelation"("nUserid","nTeamid","nCaseid","nRoleid")
    SELECT
      tm."u",
      tm."t",
      nCaseid,
      CASE WHEN team."cFlag" = 'W' THEN nRole_witness ELSE nRole_default END
    FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
    JOIN "TeamMaster" team ON team."nTeamid" = tm.t
    WHERE NOT EXISTS (
      SELECT 1 FROM "TeamRelation" tr
      WHERE tr."nCaseid" = nCaseid
        AND tr."nUserid" = tm.u
    );

    OPEN ref FOR
        SELECT 1 AS msg, "nCaseid", "cCasename", "cCaseno"
        FROM "CaseMaster"
        WHERE "nCaseid" = nCaseid;
    RETURN ref;
END;
$function$;

-- ---- from sp-audit/sp/public/et_user_team_management.sql
CREATE OR REPLACE FUNCTION public.et_user_team_management(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid; nCaseid uuid; nUserid uuid; nTeamid uuid; nRoleid uuid; nOldroleid uuid; nTRid uuid;

BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','00000000-0000-0000-0000-000000000000')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','00000000-0000-0000-0000-000000000000')::uuid;
nUserid := NULLIF(parameter ->>'nUserid','00000000-0000-0000-0000-000000000000')::uuid;
nTeamid := NULLIF(parameter ->>'nTeamid','00000000-0000-0000-0000-000000000000')::uuid;
nRoleid := NULLIF(parameter ->>'nRoleid','00000000-0000-0000-0000-000000000000')::uuid;

/*
select * from "UserMaster" order by 1 desc
select * from "BMPermission"
select * from "BDPermission"
select * from "UserSetting" where "nUserid" = 304
110
select * from "TeamRelation" where "nCaseid" = 22 and "nUserid" = 2
select * from "TeamMaster"  where "nCaseid" = 22
"BDUserlinks" , 

select * from et_user_team_management ('{"nUserid":304,"cFname":"Action 4","cLname":"Kamen 3","cEmail":"Action2@gmail.com","cPassword":"","cProfile":"test2.png","nTZid":18,"nRoleid":1,"nCaseid":22,"nTeamid":109,"permission":"E","nMasterid":2}','r1');fetch all in "r1";

select * From "TeamRelation" where "nUserid" = 304
select * from "UserPermission" where "nUserid" = 304
select * From "BMPermission" where "nUserid" = 304;
select * From "BDPermission" where "nUserid" = 304;
delete from "UserPermission" where "nUserid" = 304;
drop sequence UserPermission_pkey 
SELECT setval('"TeamRelation_nTRid_seq"',(select max("nTRid") from "TeamRelation" ) )

*/

--delete from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid;

if(nTeamid IS NOT NULL and nTeamid !='00000000-0000-0000-0000-000000000000') then 
	-- nOldroleid := (select "nRoleid" from "UserSetting" where  "nUserid" = nUserid and "nCaseid" = nCaseid);
	
	
	/*if( coalesce(nOldroleid,0) > 0 and nOldroleid != nRoleid)then 
	
		delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;
		
		if exists(select * from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" =  nRoleid)then
			insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
			select nCaseid,"nPMid","cType",nUserid,now() from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" =  nRoleid;
		else
			insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
			select nCaseid,"nPMid","cType",nUserid,now() From fun_defaultpermission(nRoleid);
		end if;
		
		update "UserSetting" set "nRoleid" = nRoleid where "nUserid" = nUserid and "nCaseid" = nCaseid;
		
	else
	
		insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
		select nCaseid,"nPMid","cType",nUserid,now() From fun_defaultpermission(nRoleid);
	
	end if;*/

	
	nOldroleid := (select "nRoleid" from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid limit 1);
	
	if(nOldroleid IS NOT NULL and nOldroleid != nRoleid) then 
		delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;
			
	end if;

	-- if(nRoleid is null) then 
	-- 	select "nRoleid" into nRoleid from "RoleMaster" where "nSrno" = 2 limit 1;
	-- end if;
	
	raise notice 'nRoleid %',nRoleid;
	if not exists (select 1 from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid) then
		insert into "UserPermission" ("nCaseid","nPMid","nUserid")
		select nCaseid,"nPMid",nUserid from "PermissionDefault" where "bStatus" = false and "nRoleid" = nRoleid;	
	end if;

	
	if exists (select * from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid) then
		update "TeamRelation" set "nTeamid" = nTeamid, "nRoleid" = nRoleid where "nCaseid" = nCaseid and "nUserid" = nUserid;
	else
		insert into "TeamRelation" ("nUserid","nTeamid","nCaseid","nRoleid")
		values(nUserid,nTeamid,nCaseid,nRoleid);
	end if;
	-- select * from "PermissionModule"
	-- select * from "UserPermission"
	-- values(nCaseid,15,nUserid);
	
	
	/*insert into "TeamRelation" ("nUserid","nTeamid","nCaseid","nRoleid")
	values(nUserid,nTeamid,nCaseid,nRoleid);*/
	
	--nTRid = (select max("nTRid") From "TeamRelation");
	
	/*
	insert into "BMPermission" ("nUserid","nBundleid","nTRid")
	select nUserid,"nBundleid" ,nTRid
	from "BundleMaster" bm
	join "SectionMaster" sm on sm."nSectionid" = bm."nSectionid"
	where sm."nCaseid" = nCaseid;
	
	
	insert into "BDPermission" ("nUserid","nBundledetailid","nTRid")
	select nUserid,"nBundledetailid" ,nTRid
	from "BundleDetail" bm
	join "SectionMaster" sm on sm."nSectionid" = bm."nSectionid"
	where sm."nCaseid" = nCaseid;
	
	
	if not exists(select * from "UserSetting" where "nUserid" = nUserid and "nCaseid" = nCaseid )then
		insert into "UserSetting"("nUserid","nCaseid","jNotification","cDef_noti","jShares_noti","cPresentation_noti","cText_noti","jNotify_byuser","cTwoway_auth","nQuota","nRoleid","jMfscolumn")
		values(nUserid,nCaseid,'{"email":"Y","online":"Y"}'::jsonb,'Y','{"fact": "Y","task": "Y","issue": "Y","doclink": "Y","weblink": "Y","f_location": "Y"}'::jsonb,'Y','Y','[]'::jsonb,'Y',1000000000000,nRoleid,'[1,2,3,4,5,6,7]'::jsonb);
	end if;*/

else
	
	delete from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid;
	delete from "UserSetting" where "nUserid" = nUserid and "nCaseid" = nCaseid;
	delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;

end if;

open ref for 
select 1 as msg,'Success' as value;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- ---- from sp-audit/sp/public/et_pm_get_case_permission.sql
CREATE OR REPLACE FUNCTION public.et_pm_get_case_permission(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid;
nCaseid uuid;
-- select * from et_individual_doc_info('{""nBundledetailid"":287419,""nUserid"":10}','r');fetch all in ""r""
-- select ""cFilesize"" from ""BundleDetail"" where 
BEGIN
nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;

    if exists (SELECT 1 FROM "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nMasterid) then 
		open ref for select 1 msg;
	else 
		open ref for select -1 msg;
	end if;
	
 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- ---- from sp-audit/sp/public/et_admin_case_assignedusers.sql
CREATE OR REPLACE FUNCTION public.et_admin_case_assignedusers(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nUserid uuid;nCaseid uuid;

BEGIN

nUserid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
/*
select * from et_admin_case_assignedusers ('{"nCaseid":"22-uuid-format","nMasterid":"2-uuid-format"}','refcursor'); FETCH All in "refcursor";

*/

open ref for 
select "nTeamid" as t,"nUserid" as u,"nRoleid" as r
from "TeamRelation" 
where "nCaseid" = nCaseid;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- ---- from sp-audit/sp/public/et_admin_insertupdate_case.sql
CREATE OR REPLACE FUNCTION public.et_admin_insertupdate_case(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nUserid       uuid;
    nCaseid       uuid;
    cCasename     text;
    cDesc         text;
    permission    text;
    cCaseno       text;
    cClaimant     text;
    cRespondent   text;
    cTClaimant    text;
    cTRespondent  text;
    cIndexheader  text;
    nICid         uuid;
    -- Hearing schedule (2026-09-14): venue wall-clock start, IANA zone, length in days.
    dHearingDt        timestamp;
    cHearingTimezone  text;
    nHearingDays      integer;
BEGIN
    nUserid      := NULLIF(parameter ->> 'nMasterid','')::uuid;
    nCaseid      := NULLIF(parameter ->> 'nCaseid','')::uuid;
    cCasename    :=  parameter ->> 'cCasename';
    cDesc        :=  parameter ->> 'cDesc';
    permission   :=  parameter ->> 'permission';
    cCaseno      :=  parameter ->> 'cCaseno';
    cClaimant    :=  parameter ->> 'cClaimant';
    cRespondent  :=  parameter ->> 'cRespondent';
    cTClaimant   :=  parameter ->> 'cTClaimant';
    cTRespondent :=  parameter ->> 'cTRespondent';
    cIndexheader :=  parameter ->> 'cIndexheader';
    dHearingDt       := NULLIF(parameter ->> 'dHearingDt','')::timestamp;
    cHearingTimezone := NULLIF(parameter ->> 'cHearingTimezone','');
    nHearingDays     := NULLIF(parameter ->> 'nHearingDays','')::integer;

    IF permission = 'N' THEN
        IF NOT EXISTS (
            SELECT *
              FROM "UserMaster"
             WHERE "nUserid" = nUserid
               AND "isAdmin" = true
        ) THEN
            OPEN ref FOR
                SELECT -1 as msg, 'Admin rights required' as value;
        ELSE
            IF NOT EXISTS (
                SELECT 1
                  FROM "CaseMaster"
                 WHERE upper("cCasename") = upper(cCasename)
                    OR upper("cCaseno")   = upper(cCaseno)
            ) THEN
                INSERT INTO "CaseMaster"(
                    "cCasename","dCreateDt","nCreateId","cDesc","cCaseno",
                    "cClaimant","cRespondent","cTClaimant","cTRespondent","cIndexheader",
                    "cTranscriptMode",
                    "dHearingDt","cHearingTimezone","nHearingDays"
                )
                VALUES(
                    cCasename, now(), nUserid, cDesc, cCaseno,
                    cClaimant, cRespondent, cTClaimant, cTRespondent, cIndexheader,
                    'HTML',
                    dHearingDt, cHearingTimezone, nHearingDays
                )
                RETURNING "nCaseid" INTO nCaseid;

                INSERT INTO "TeamMaster"(
                    "cTeamname","dCreateDt","nCreateId","nCaseid","cFlag","cClr"
                )
                SELECT
                    "cCodename", now(), nUserid, nCaseid,
                    COALESCE(("jOther"->>'flag')::text, ''),
                    ("jOther"->>'cClr')::text
                  FROM "Codemaster"
                 WHERE "nCategoryid" = 11
              ORDER BY "nSerialno";

                INSERT INTO "SectionMaster"(
                    "cFolder","cIcon","nCaseid","nUserid","cFoldertype","cMsg"
                )
                SELECT
                    "cCodename", "jOther"->>'icon', nCaseid, NULL,
                    "jOther"->>'cFlag', ("jOther"->>'cMsg')::text
                  FROM "Codemaster"
                 WHERE "nCategoryid" = 13
                   AND ("jOther"->>'cFlag')::text IN ('MB','TS')
              ORDER BY "nSerialno";

                INSERT INTO "IssueCategory"(
                    "nCaseid","cCategory","nUserid","dCreateDt","cICtype"
                )
                VALUES(
                    nCaseid, 'Unassigned',
                    null,
                    now(), 'U'
                )
                RETURNING "nICid" INTO nICid;

                INSERT INTO "RIssueMaster"(
                    "cIName","cColor","nICid","nUserid","dCreatedt","nCaseid"
                )
                VALUES(
                    'Unassigned', 'FFA94D',
                    nICid,
                    null,
                    now(), nCaseid
                );

                insert into "RolePermission" ("nPMid","cType","nCaseid","nRoleid","dModifydt")
                select "nPMid",'R',nCaseid,r."nRoleid",now() from "RoleMaster" r
                join "PermissionDefault" pd on pd."nRoleid" = r."nRoleid" where "bStatus" = false ;

                OPEN ref FOR
                    SELECT 1 as msg, 'Case Created' as value, "nCaseid"
                      FROM "CaseMaster"
                     WHERE "nCaseid" = nCaseid;

                INSERT INTO public."LogCaseMaster"(
                    "nLCatid","nCaseid","cCasename","cCaseno","nMasterid"
                )
                SELECT
                    7, "nCaseid", "cCasename", "cCaseno", nUserid
                  FROM "CaseMaster"
                 WHERE "nCaseid" = nCaseid;
            ELSE
                OPEN ref FOR
                    SELECT -1 as msg, 'Case already exists' as value;
            END IF;
        END IF;
    END IF;

    IF permission = 'E' THEN
        IF EXISTS (
            SELECT 1
              FROM "TeamRelation" t
             WHERE t."nCaseid" = nCaseid
               AND t."nUserid" = nUserid
               AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
            UNION
            SELECT 1
              FROM "UserMaster"
             WHERE "nUserid" = nUserid
               AND "isAdmin" = true
        ) THEN
            IF NOT EXISTS (
                SELECT 1
                  FROM "CaseMaster"
                 WHERE (
                       upper("cCasename") = upper(cCasename)
                    OR upper("cCaseno")   = upper(cCaseno)
                   )
                   AND "nCaseid" <> nCaseid
            ) THEN
                UPDATE "CaseMaster"
                   SET "cCasename"  = cCasename,
                       "cCaseno"    = cCaseno,
                       "cDesc"      = cDesc,
                       "cClaimant"  = cClaimant,
                       "cRespondent"= cRespondent,
                       "cTClaimant" = cTClaimant,
                       "cTRespondent"= cTRespondent,
                       "cIndexheader"= cIndexheader,
                       -- Key-presence guarded: a client that does not send the hearing keys
                       -- (the legacy admin app) leaves the stored schedule untouched; the
                       -- new admin always sends them, with '' / null to clear.
                       "dHearingDt"       = CASE WHEN (parameter::jsonb) ? 'dHearingDt'       THEN dHearingDt       ELSE "dHearingDt"       END,
                       "cHearingTimezone" = CASE WHEN (parameter::jsonb) ? 'cHearingTimezone' THEN cHearingTimezone ELSE "cHearingTimezone" END,
                       "nHearingDays"     = CASE WHEN (parameter::jsonb) ? 'nHearingDays'     THEN nHearingDays     ELSE "nHearingDays"     END,
                       "dUpdateDt"  = now(),
                       "nUpdateId"  = nUserid
                 WHERE "nCaseid"   = nCaseid;

                OPEN ref FOR
                    SELECT 1 as msg, 'Case updated' as value, "nCaseid"
                      FROM "CaseMaster"
                     WHERE "nCaseid" = nCaseid;
            ELSE
                OPEN ref FOR
                    SELECT -1 as msg, 'Case already exists' as value;
            END IF;

            INSERT INTO public."LogCaseMaster"(
                "nLCatid","nCaseid","cCasename","cCaseno","nMasterid"
            )
            SELECT
                8, "nCaseid", "cCasename", "cCaseno", nUserid
              FROM "CaseMaster"
             WHERE "nCaseid" = nCaseid;
        ELSE
            OPEN ref FOR
                SELECT -1 as msg, 'Admin rights required' as value;
        END IF;
    END IF;

    RETURN ref;
END;
$function$;

-- ---- from sp-audit/sp/public/et_pm_role_modules.sql
CREATE OR REPLACE FUNCTION public.et_pm_role_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nRoleid := (parameter ->>'nRoleid')::uuid;
/*
 select * from et_pm_role_modules('{""nMasterid"":2,""nRoleid"":2,""cStatus"":""A"",""nCaseid"":22}','r1');FETCH All in ""r1""

select * From ""PermissionModule""
*/

	
OPEN ref1 FOR 

select p."nPMid",p."cModule",case when count(rp."nRPid")>0 then false else true end as "bValue"
from "PermissionModule" p
left join "RolePermission" rp on rp."nCaseid" = nCaseid and rp."nRoleid" = nRoleid and rp."nPMid" = p."nPMid"
group by p."nPMid",p."cModule";

RETURN NEXT ref1;

	 
END;
$function$;

-- ---- from sp-audit/sp/public/et_pm_update_modules.sql
CREATE OR REPLACE FUNCTION public.et_pm_update_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid; nUserid uuid; bValue boolean; nPMid int;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nRoleid := (parameter ->>'nRoleid')::uuid;
nUserid := (parameter ->>'nUserid')::uuid;
bValue := (parameter ->>'bValue')::boolean;
nPMid := (parameter ->>'nPMid')::int;

/*
 select * from et_pm_update_modules('{""nMasterid"":2,""nRoleid"":2,""cStatus"":""A"",""nCaseid"":22}','r1');FETCH All in ""r1""

select * From ""PermissionModule""
select * From ""RolePermission""
select * From ""UserPermission""
*/

if(nRoleid IS NOT NULL) then

	if(bValue) then
		delete from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" = nPMid;		
		delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" = nPMid and "nUserid" in (select "nUserid" from "TeamRelation" where "nRoleid" = nRoleid and "nCaseid" = nCaseid);		
	else
		if not exists(select * from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" = nPMid) then
				insert into "RolePermission"("nCaseid","nPMid","nRoleid","dModifydt")
				values(nCaseid,nPMid,nRoleid,now());
		end if;
		
		
		insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,nPMid,tr."nUserid",now() 
		from "TeamRelation" tr where tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid and not exists (
			select * from "UserPermission" up where up."nCaseid" = nCaseid and up."nPMid" = nPMid and up."nUserid" = tr."nUserid"
		);
		
		
	end if;

else

	if(bValue) then
		delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" = nPMid and "nUserid" = nUserid;
	else
		if not exists(select * from "UserPermission" where "nCaseid" = nCaseid and "nPMid" = nPMid and "nUserid" = nUserid) then
			insert into "UserPermission"("nCaseid","nPMid","nUserid","dCreateDt")
			values(nCaseid,nPMid,nUserid,now());
		end if;
	end if;
end if;

OPEN ref1 FOR 

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;
	 
END;
$function$;
COMMIT;
