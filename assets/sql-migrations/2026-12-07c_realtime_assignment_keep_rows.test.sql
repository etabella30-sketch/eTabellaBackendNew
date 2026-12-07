-- 2026-12-07c_realtime_assignment_keep_rows.test.sql
--
-- Scratch-database test of 2026-12-07c_realtime_assignment_keep_rows.up.sql (Task 31 fix round 3, item 7).
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "RSessionDetail"). It creates the cut-down tables the function touches, installs the 2026-12-07a body
-- (acl copy; md5 checked), then the up script (unless psql variable skip_up is set: the red run), and checks:
--   K1 a listed person keeps their row (nSDid) and preferences (cDefHIssues, nLID), still marked;
--   K2 another person's preference-only row (not listed, "bAssigned" false) survives;
--   K3 a person taken off (an assignment row) is deleted, as the function intends;
--   K4 a new person is inserted, marked; K5 a listed person's preference-only row is kept and becomes the assignment
--   (marked, type set, nSDid and preferences kept); K6 the type sent is applied and a deletion date cleared;
--   K7 the same with jUserid sent as a JSON text and with upper-case ids;
--   K8 (fix round 4, I-1) a row with a NULL nUserid survives both saves, as under the old body (the old keep test
--   was NULL for it, so its DELETE never removed it);
--   U0 the installed body is the 2026-12-07c one (checked after the behaviour, so a wrong body fails on behaviour first);
--   S1 second run, S2 down (2026-12-07a body back), S3 up again.
-- Nothing outside the scratch database is touched.
-- Run:
--   psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-07c_realtime_assignment_keep_rows.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 21) <> 'etabella_scratch_acl_' THEN
    RAISE EXCEPTION 'refusing to run on database % (only etabella_scratch_acl_*)', current_database();
  END IF;
  IF to_regclass('public."RSessionDetail"') IS NOT NULL THEN
    RAISE EXCEPTION 'database % already has "RSessionDetail"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

CREATE TABLE public."RSessionMaster" ("nSesid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nCaseid" uuid, "nRTSid" uuid, "cNotifytype" text, "dDelDt" timestamp);
CREATE TABLE public."RSessionDetail" ("nSDid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nSesid" uuid, "nUserid" uuid, "cUsertype" character varying,
  "dDelDt" timestamp, "cDefHIssues" jsonb, "nLID" uuid, last_modified_at timestamptz DEFAULT now(), "bAssigned" boolean NOT NULL DEFAULT false);
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The 2026-12-07a body (acl database, pg_get_functiondef, 2026-12-07).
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

delete from "RSessionDetail" where "nSesid" = nSesid and (jUserid @> ('{"u":"'|| "nUserid" ||'"}')::jsonb ) = false;

insert into "RSessionDetail"("nSesid","nUserid","cUsertype","bAssigned")
select nSesid,t."u",t."t",true From jsonb_to_recordset(jUserid) as t("u" uuid,"t" text) 
where not exists (select * from "RSessionDetail" sd where sd."nSesid" = nSesid and sd."nUserid" = t."u");

-- 2026-12-07a: a person already on the session (for example a row issue/setdefault made) is now really assigned.
update "RSessionDetail" sd set "bAssigned" = true
from jsonb_to_recordset(jUserid) as t("u" uuid,"t" text)
where sd."nSesid" = nSesid and sd."nUserid" = t."u" and sd."bAssigned" is distinct from true;

open ref for
select 1 as msg,'Assigned' as value,nSesid as "nSesid"
;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

CREATE FUNCTION pg_temp.h(sig text) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure(sig) $$;
CREATE FUNCTION pg_temp.check(name text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, detail; END IF;
  RAISE NOTICE 'PASS %', name;
END $$;
CREATE FUNCTION pg_temp.assign(payload text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_realtime_assignment(payload::json, 'ra');
  EXECUTE 'CLOSE ra';
END $$;
CREATE FUNCTION pg_temp.row_of(u uuid) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT coalesce(string_agg(concat_ws('|', "nSDid", "cUsertype", "bAssigned", "dDelDt" IS NULL, "cDefHIssues"::text, "nLID"), ';'), 'none')
    FROM public."RSessionDetail" WHERE "nSesid" = '70000000-0000-4000-8000-000000000001' AND "nUserid" = u $$;

SELECT pg_temp.check('H0 fixture: the installed body is the 2026-12-07a one', pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9c102ade5b10e436be929d10715107cb', pg_temp.h('public.et_realtime_assignment(json, refcursor)'));

\if :{?skip_up}
\echo 'skip_up set: checking the 2026-12-07a body (expected to FAIL at K1)'
\else
\ir 2026-12-07c_realtime_assignment_keep_rows.up.sql
\endif

-- People: A listed with preferences (assigned); B listed, a preference-only row; C taken off (assigned, not listed);
-- D someone else's preference-only row (not listed); E new; F listed, soft-deleted and typed 'O' (type changes to 'T');
-- G a row with a NULL nUserid (acl has 21 such 'T' rows, one per session).
INSERT INTO public."RSessionMaster" ("nSesid", "nCaseid") VALUES ('70000000-0000-4000-8000-000000000001', '60000000-0000-4000-8000-000000000001');
INSERT INTO public."RSessionDetail" ("nSDid", "nSesid", "nUserid", "cUsertype", "bAssigned", "cDefHIssues", "nLID", "dDelDt") VALUES
  ('5d000000-0000-4000-8000-00000000000a', '70000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000a', 'T', true, '[{"nIid":"i1"}]', '90000000-0000-4000-8000-000000000001', null),
  ('5d000000-0000-4000-8000-00000000000b', '70000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000b', null, false, '[{"nIid":"i2"}]', '90000000-0000-4000-8000-000000000002', null),
  ('5d000000-0000-4000-8000-00000000000c', '70000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000c', 'T', true, null, null, null),
  ('5d000000-0000-4000-8000-00000000000d', '70000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000d', null, false, '[{"nIid":"i4"}]', '90000000-0000-4000-8000-000000000004', null),
  ('5d000000-0000-4000-8000-00000000000f', '70000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000f', 'O', true, null, null, now()),
  ('5d000000-0000-4000-8000-000000000010', '70000000-0000-4000-8000-000000000001', null, 'T', true, null, null, null);

SELECT pg_temp.assign('{"nCaseid":"60000000-0000-4000-8000-000000000001","nSesid":"70000000-0000-4000-8000-000000000001","nRTSid":"","cNotifytype":"N","jUserid":[{"u":"a0000000-0000-4000-8000-00000000000a","t":"T"},{"u":"a0000000-0000-4000-8000-00000000000b","t":"T"},{"u":"a0000000-0000-4000-8000-00000000000e","t":"T"},{"u":"a0000000-0000-4000-8000-00000000000f","t":"T"}]}');

SELECT pg_temp.check('K1 a listed person keeps their row and preferences, still marked',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000a') = '5d000000-0000-4000-8000-00000000000a|T|t|t|[{"nIid": "i1"}]|90000000-0000-4000-8000-000000000001',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000a'));
SELECT pg_temp.check('K2 another person''s preference-only row survives, unmarked',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000d') = '5d000000-0000-4000-8000-00000000000d|f|t|[{"nIid": "i4"}]|90000000-0000-4000-8000-000000000004',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000d'));
SELECT pg_temp.check('K3 a person taken off (assignment row) is deleted, as intended',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000c') = 'none', pg_temp.row_of('a0000000-0000-4000-8000-00000000000c'));
SELECT pg_temp.check('K4 a new person is inserted, marked',
  (SELECT count(*) FROM public."RSessionDetail" WHERE "nUserid" = 'a0000000-0000-4000-8000-00000000000e' AND "bAssigned" AND "cUsertype" = 'T') = 1,
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000e'));
SELECT pg_temp.check('K5 a listed person''s preference-only row is kept and becomes the assignment',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000b') = '5d000000-0000-4000-8000-00000000000b|T|t|t|[{"nIid": "i2"}]|90000000-0000-4000-8000-000000000002',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000b'));
SELECT pg_temp.check('K6 the type sent is applied and the deletion date cleared (row kept)',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000f') = '5d000000-0000-4000-8000-00000000000f|T|t|t',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000f'));
SELECT pg_temp.check('K6b one row per person', NOT EXISTS (SELECT 1 FROM public."RSessionDetail" GROUP BY "nSesid", "nUserid" HAVING count(*) > 1), '');

-- K7: the JSON-text payload form, upper-case ids; A and B stay listed, E and F are taken off.
SELECT pg_temp.assign('{"nCaseid":"60000000-0000-4000-8000-000000000001","nSesid":"70000000-0000-4000-8000-000000000001","nRTSid":"","cNotifytype":"N","jUserid":"[{\"u\":\"A0000000-0000-4000-8000-00000000000A\",\"t\":\"O\"},{\"u\":\"A0000000-0000-4000-8000-00000000000B\",\"t\":\"T\"}]"}');
SELECT pg_temp.check('K7 JSON-text payload with upper-case ids: listed rows kept (type updated), the others taken off, D survives',
  pg_temp.row_of('a0000000-0000-4000-8000-00000000000a') = '5d000000-0000-4000-8000-00000000000a|O|t|t|[{"nIid": "i1"}]|90000000-0000-4000-8000-000000000001'
  AND pg_temp.row_of('a0000000-0000-4000-8000-00000000000b') LIKE '5d000000-0000-4000-8000-00000000000b|T|t|t|%'
  AND pg_temp.row_of('a0000000-0000-4000-8000-00000000000e') = 'none'
  AND pg_temp.row_of('a0000000-0000-4000-8000-00000000000f') = 'none'
  AND pg_temp.row_of('a0000000-0000-4000-8000-00000000000d') LIKE '5d000000-0000-4000-8000-00000000000d|f|t|%',
  (SELECT string_agg("nUserid"::text || '=' || pg_temp.row_of("nUserid"), ' ; ') FROM public."RSessionDetail"));

SELECT pg_temp.check('K8 a row with a NULL nUserid survives both saves, unchanged',
  (SELECT coalesce(string_agg(concat_ws('|', "nSDid", "cUsertype", "bAssigned", "dDelDt" IS NULL), ';'), 'none')
     FROM public."RSessionDetail" WHERE "nSesid" = '70000000-0000-4000-8000-000000000001' AND "nUserid" IS NULL)
    = '5d000000-0000-4000-8000-000000000010|T|t|t',
  (SELECT coalesce(string_agg("nSDid"::text, ';'), 'none') FROM public."RSessionDetail" WHERE "nUserid" IS NULL));

\if :{?skip_up}
\echo 'skip_up: stop here'
\q
\endif
SELECT pg_temp.check('U0 after up: the 2026-12-07c body', pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9f719767d9ba5386db92f3cd674e0be6', pg_temp.h('public.et_realtime_assignment(json, refcursor)'));

\ir 2026-12-07c_realtime_assignment_keep_rows.up.sql
SELECT pg_temp.check('S1 second run: body unchanged', pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9f719767d9ba5386db92f3cd674e0be6', pg_temp.h('public.et_realtime_assignment(json, refcursor)'));
\ir 2026-12-07c_realtime_assignment_keep_rows.down.sql
SELECT pg_temp.check('S2 down: the 2026-12-07a body is back, rows untouched',
  pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9c102ade5b10e436be929d10715107cb' AND pg_temp.row_of('a0000000-0000-4000-8000-00000000000d') LIKE '5d000000-0000-4000-8000-00000000000d|f|t|%', pg_temp.h('public.et_realtime_assignment(json, refcursor)'));
\ir 2026-12-07c_realtime_assignment_keep_rows.up.sql
SELECT pg_temp.check('S3 up again', pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9f719767d9ba5386db92f3cd674e0be6', pg_temp.h('public.et_realtime_assignment(json, refcursor)'));

\echo 'ALL TASK 31 FIX ROUND 3 (ITEM 7) ASSIGNMENT KEEP-ROWS TESTS PASSED (incl. fix round 4 K8)'
