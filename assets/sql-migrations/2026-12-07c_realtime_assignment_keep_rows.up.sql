-- 2026-12-07c_realtime_assignment_keep_rows.up.sql
--
-- Why
-- ---
-- Task 31 fix round 3, item 7 (owner decision 2026-12-07, "Fix on test stack now"). public.et_realtime_assignment
-- (session/assign) keeps a row when `jUserid @> '{"u":"<nUserid>"}'`. jUserid is a jsonb LIST of {"u","t"} objects
-- (both payload forms: a JSON string and a native array both arrive as a list through ->>), and a list never contains a
-- bare object, so the test is always false and the DELETE removes EVERY RSessionDetail row of the session on each save.
-- The INSERT then re-creates rows for the people listed. Effect today: a person still listed loses their row id (nSDid)
-- and their preferences (cDefHIssues, nLID); a preference-only row of someone not listed (issue/setdefault,
-- updateHighlightIssueIds, the venue preference upload) is deleted as well.
--
-- What the function intends for people taken off: delete their RSessionDetail rows of that session (a hard delete; it
-- never used "dDelDt"). That stays: their ASSIGNMENT rows ("bAssigned" IS TRUE, 2026-12-07a) are deleted as before.
--
-- What (CREATE OR REPLACE only; same signature, language, volatility; not SECURITY DEFINER)
-- ----
--   * keep test: a row is kept when its nUserid is one of the listed "u" (uuid comparison, so the letter case of the
--     payload does not matter), i.e. the equivalent of `jUserid @> jsonb_build_array(jsonb_build_object('u', "nUserid"))`
--     for both payload forms;
--   * only rows with "bAssigned" IS TRUE of people not listed are deleted (taken off); a preference-only row of someone
--     else is not an assignment and stays;
--   * a row with a NULL nUserid is never deleted (fix round 4, I-1): the old keep test was NULL for it, so the old
--     DELETE kept it; acl has 21 such rows ('T', one per session). Nothing here deletes a row the old body kept.
--   * a listed person's kept row is marked "bAssigned" = true (as 2026-12-07a), and also gets the type sent
--     ("cUsertype") and "dDelDt" = NULL: what the old delete + insert gave every listed person.
--   * new people: inserted as before ("bAssigned" true).
--
-- Rows
-- ----
-- None by this script. The function, when called, writes less than before (it no longer deletes listed people's rows).
--
-- Safety
-- ------
--   * One transaction; database guard (etabella.expected_database, default etabella_tech_uuid).
--   * Needs 2026-12-07a (the column); stops otherwise.
--   * Drift guard (md5 of the whitespace-collapsed body): public.et_realtime_assignment(json, refcursor) 2026-12-07a body
--     9c102ade5b10e436be929d10715107cb | 2026-12-07c round-3 body 419736c221db52a41c77d4ab0a880d92 (applied on the acl test stack only)
--     | 2026-12-07c body 9f719767d9ba5386db92f3cd674e0be6 (this file). Anything else stops with "Drift" and changes nothing.
--     A second run changes nothing.
--   * Test: 2026-12-07c_realtime_assignment_keep_rows.test.sql (a new scratch database only). Rollback: 2026-12-07c_realtime_assignment_keep_rows.down.sql.
--   * Production: NOT applied. It is on the approvals list for a separate yes.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-07c_realtime_assignment_keep_rows.up.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the 2026-12-07c et_realtime_assignment migration';
  END IF;
END $$;

DO $$
DECLARE
  v text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_assignment(json, refcursor)'));
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'RSessionDetail' AND column_name = 'bAssigned') THEN
    RAISE EXCEPTION '"RSessionDetail"."bAssigned" is missing: run 2026-12-07a first; nothing was changed';
  END IF;
  IF v IS NULL OR v NOT IN ('9c102ade5b10e436be929d10715107cb', '419736c221db52a41c77d4ab0a880d92', '9f719767d9ba5386db92f3cd674e0be6') THEN
    RAISE EXCEPTION 'Drift: public.et_realtime_assignment(json, refcursor) (md5 %) is not the 2026-12-07a body or a 2026-12-07c body (round 3 or round 4); nothing was changed', v;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.et_realtime_assignment(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nCaseid uuid;nSesid uuid;jUserid jsonb;nRTSid uuid;cNotifytype text;

BEGIN

nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
nSesid := NULLIF(parameter ->>'nSesid','')::uuid;
jUserid := parameter ->>'jUserid';
nRTSid := NULLIF(parameter ->>'nRTSid','')::uuid;
cNotifytype := parameter ->>'cNotifytype';
/*
select * from et_realtime_assignment ('{"nCaseid":22,"nSesid":3,"nRTSid":1,"cNotifytype":"N","jUserid":"[{\"u\":4,\"t\":\"O\"},{\"u\":59,\"t\":\"O\"},{\"u\":123,\"t\":\"T\"},{\"u\":304,\"t\":\"T\"},{\"u\":36,\"t\":\"T\"},{\"u\":142,\"t\":\"T\"},{\"u\":216,\"t\":\"T\"}]","cUnicuserid":"mw0a2bm2od"}','r1');fetch all in "r1";
select * from "RSessionMaster"
select * from "RSessionDetail" where "nSesid" = 10
select * from "RealtimeServers"
select * from "UserMaster"
*/

update "RSessionMaster" set "nRTSid" = nRTSid,"cNotifytype"=cNotifytype  where "nSesid" = nSesid;

-- 2026-12-07c: jUserid is a list, so the old keep test (list @> object) was never true and every row of the session was
-- deleted on each save: the people still listed lost their row (nSDid) and preferences, other people their preference
-- rows. Now only the assignment rows ("bAssigned") of people taken off are removed, as the function intends; a person
-- still listed keeps their row; a preference-only row of someone else is not an assignment and stays.
-- Fix round 4 (I-1): a row with a NULL nUserid is never deleted here; the old keep test was NULL for it, so the old
-- DELETE kept it, and the owner decision covers only people taken off.
delete from "RSessionDetail" sd where sd."nSesid" = nSesid and sd."bAssigned" is true and sd."nUserid" is not null
  and not exists (select 1 from jsonb_to_recordset(jUserid) as k("u" uuid) where k."u" = sd."nUserid");

insert into "RSessionDetail"("nSesid","nUserid","cUsertype","bAssigned")
select nSesid,t."u",t."t",true From jsonb_to_recordset(jUserid) as t("u" uuid,"t" text) 
where not exists (select * from "RSessionDetail" sd where sd."nSesid" = nSesid and sd."nUserid" = t."u");

-- 2026-12-07a: a person already on the session (for example a row issue/setdefault made) is now really assigned.
-- 2026-12-07c: their kept row also gets what the old delete + insert gave it: the type sent and no deletion date.
update "RSessionDetail" sd set "bAssigned" = true, "cUsertype" = t."t", "dDelDt" = null
from jsonb_to_recordset(jUserid) as t("u" uuid,"t" text)
where sd."nSesid" = nSesid and sd."nUserid" = t."u"
  and (sd."bAssigned" is distinct from true or sd."cUsertype" is distinct from t."t" or sd."dDelDt" is not null);

open ref for
select 1 as msg,'Assigned' as value,nSesid as "nSesid"
;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

COMMIT;
