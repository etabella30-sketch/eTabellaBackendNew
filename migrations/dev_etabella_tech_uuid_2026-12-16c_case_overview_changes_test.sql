-- Test of dev_etabella_tech_uuid_2026-12-16c_case_overview_changes.sql. ISOLATED test database (etabella) only.
-- Everything runs in ONE transaction that is ROLLED BACK at the end: every fixture row (cases, teams, users, team rows,
-- sections, documents, role log, permission logs, import log, access-limit log rows) exists only inside it.
-- Each check prints "PASS <name>"; the first mismatch raises an exception and stops the run (psql exits non-zero).
-- Without the migration applied the first call fails: function public.et_case_overview_changes(json, refcursor) does
-- not exist (the RED step).
--   docker cp <this file> iso-postgres:/tmp/t.sql
--   docker exec iso-postgres sh -c 'psql -U postgres -d etabella -v ON_ERROR_STOP=1 -f /tmp/t.sql'
\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'etabella' THEN
    RAISE EXCEPTION 'This test is for the isolated test database (etabella); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

SET LOCAL client_min_messages = notice;
-- The server's zone for this test (controller ruling 3): the tables' "timestamp without time zone" columns hold
-- server-local wall times, so every fixture time below is a wall time in Asia/Kolkata (UTC+05:30).
SET LOCAL TimeZone = 'Asia/Kolkata';

-- The rows of one call, in cursor order, as [{cId, dWhen, cText}]; also checks the cursor's column types.
-- The caller (nMasterid, final review FI3) is a person with no hide rows unless the call names one.
CREATE FUNCTION pg_temp.chg(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c refcursor := 'cov_changes_test'; r record; out jsonb := '[]';
BEGIN
  IF NOT p ? 'nMasterid' THEN p := p || '{"nMasterid": "00000000-0000-4000-8000-0000000000c1"}'::jsonb; END IF;
  PERFORM public.et_case_overview_changes(p::json, c);
  LOOP
    FETCH c INTO r;
    EXIT WHEN NOT FOUND;
    IF pg_typeof(r."cId")::text <> 'text' OR pg_typeof(r."dWhen")::text <> 'timestamp with time zone'
       OR pg_typeof(r."cText")::text <> 'text' THEN
      RAISE EXCEPTION 'FAIL column types: cId %, dWhen %, cText %', pg_typeof(r."cId"), pg_typeof(r."dWhen"), pg_typeof(r."cText");
    END IF;
    out := out || jsonb_build_array(jsonb_build_object('cId', r."cId", 'dWhen', r."dWhen", 'cText', r."cText"));
  END LOOP;
  CLOSE c;
  RETURN out;
END $f$;
-- The texts of an answer, in order.
CREATE FUNCTION pg_temp.texts(rows jsonb) RETURNS jsonb LANGUAGE sql AS $f$
  SELECT coalesce(jsonb_agg(e -> 'cText' ORDER BY i), '[]'::jsonb) FROM jsonb_array_elements($1) WITH ORDINALITY AS t(e, i)
$f$;
-- The dWhen of the row with this text (the first one).
CREATE FUNCTION pg_temp.when_of(rows jsonb, txt text) RETURNS timestamptz LANGUAGE sql AS $f$
  SELECT (e ->> 'dWhen')::timestamptz FROM jsonb_array_elements($1) WITH ORDINALITY AS t(e, i) WHERE e ->> 'cText' = $2 ORDER BY i LIMIT 1
$f$;
-- The cId of the row with this text (the first one).
CREATE FUNCTION pg_temp.id_of(rows jsonb, txt text) RETURNS text LANGUAGE sql AS $f$
  SELECT e ->> 'cId' FROM jsonb_array_elements($1) WITH ORDINALITY AS t(e, i) WHERE e ->> 'cText' = $2 ORDER BY i LIMIT 1
$f$;
-- Newest first: every dWhen is at or before the one above it.
CREATE FUNCTION pg_temp.newest_first(rows jsonb) RETURNS boolean LANGUAGE sql AS $f$
  SELECT coalesce(bool_and(w <= prev), true)
    FROM (SELECT (e ->> 'dWhen')::timestamptz AS w, lag((e ->> 'dWhen')::timestamptz) OVER (ORDER BY i) AS prev
            FROM jsonb_array_elements($1) WITH ORDINALITY AS t(e, i)) x
   WHERE prev IS NOT NULL
$f$;
-- Every cId once.
CREATE FUNCTION pg_temp.ids_unique(rows jsonb) RETURNS boolean LANGUAGE sql AS $f$
  SELECT count(*) = count(DISTINCT e ->> 'cId') AND bool_and(coalesce(e ->> 'cId', '') <> '') FROM jsonb_array_elements($1) e
$f$;
CREATE FUNCTION pg_temp.ok(name text, cond boolean) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF cond IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %', name; END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;
CREATE FUNCTION pg_temp.eq(name text, got jsonb, want jsonb) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL %: got %, want %', name, got, want; END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;

-- =====================================================================================================================
-- 1. One fixture case with every source. Teams A and B.
--    Ann A (A), Bob B (B), Cat AB (A and B), Dan A (A; INACTIVE on B), Lee Lead (A: team A's Case Admin),
--    Eve (no last name, on no team, not a super admin), Sam Admin (a super admin: "UserMaster"."isAdmin", on no team),
--    a "ghost" (an ACTIVE member of B who is no user), and an id that is no user at all.
--    Ann is also active on B, but in ANOTHER case: that never makes her visible to team B here.
--    The actor rule (task review fix 1): a team view (bSuper false) names an actor only when the actor is a super admin
--    or an active member of one of its teams in this case, and is a user; anyone else is "Someone" and "none" in the cId.
--    All times are server-local (Asia/Kolkata) on 2001-03-01 unless said; each row's time is in its comment.
-- =====================================================================================================================
DO $changes$
DECLARE
  cs uuid := gen_random_uuid(); oc uuid := gen_random_uuid();
  tA uuid := gen_random_uuid(); tB uuid := gen_random_uuid(); tGone uuid := gen_random_uuid();
  uA uuid := gen_random_uuid(); uB uuid := gen_random_uuid(); uAB uuid := gen_random_uuid(); uAI uuid := gen_random_uuid();
  uEve uuid := gen_random_uuid(); uSam uuid := gen_random_uuid(); uNone uuid := gen_random_uuid();
  uLead uuid := gen_random_uuid(); uGhost uuid := gen_random_uuid();
  pubSec uuid := gen_random_uuid(); privSec uuid := gen_random_uuid(); plainSec uuid := gen_random_uuid();
  otherSec uuid := gen_random_uuid(); folder uuid := gen_random_uuid();
  allRows jsonb; teamB jsonb; teamA jsonb; caseOnly jsonb; s jsonb;
  viewer uuid := gen_random_uuid(); b1 uuid;                              -- final review FI3
BEGIN
  INSERT INTO "CaseMaster" ("nCaseid", "cCasename") VALUES (cs, 'CHG test case'), (oc, 'CHG other case');
  INSERT INTO "TeamMaster" ("nTeamid", "nCaseid", "cTeamname") VALUES (tA, cs, 'CHG A'), (tB, cs, ' CHG B ');
  INSERT INTO "UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin") VALUES
    (uA,    'Ann', 'A',    'chg-a@test.invalid',    false),
    (uB,    'Bob', 'B',    'chg-b@test.invalid',    false),
    (uAB,   'Cat', 'AB',   'chg-ab@test.invalid',   false),
    (uAI,   'Dan', 'A',    'chg-ai@test.invalid',   false),
    (uEve,  ' Eve', NULL,  'chg-eve@test.invalid',  false),
    (uSam,  'Sam', 'Admin','chg-sam@test.invalid',  true),
    (uLead, 'Lee', 'Lead', 'chg-lead@test.invalid', NULL);
  INSERT INTO "TeamRelation" ("nCaseid", "nTeamid", "nUserid", "cStatus") VALUES
    (cs, tA, uA, 'A'), (cs, tB, uB, 'A'), (cs, tA, uAB, 'A'), (cs, tB, uAB, 'A'),
    (cs, tA, uAI, 'A'), (cs, tB, uAI, 'I'),
    (cs, tA, uLead, 'A'), (cs, tB, uGhost, 'A'),
    (oc, tB, uA, 'A');

  -- Documents (BundleDetail.dCreateDt is server-local). Grouped by creator and server-local day:
  --   Ann: 00:10, 09:00, 09:30 on 03-01 (one group of 3; 00:10 IST is 02-28 in UTC) and 23:50 on 02-28 (a group of 1).
  --   Dan: 22:00 on 02-28. Bob: 10:00 (the known time: 04:30 UTC). Nobody (nCreateId NULL): 08:00 on 02-27.
  --   Out of scope (Bob, 09:40-09:45): private section, not a Master Bundle section, deleted, index file, folder gone,
  --   another case's section.
  INSERT INTO "SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype", "nUserid") VALUES
    (pubSec,   cs, 'CHG bundle',         'MB', NULL),
    (privSec,  cs, 'CHG private bundle', 'MB', uB),
    (plainSec, cs, 'CHG other section',  'M',  NULL),
    (otherSec, oc, 'CHG other case',     'MB', NULL);
  INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "cBundlename") VALUES (folder, pubSec, 'CHG folder');
  INSERT INTO "BundleDetail" ("nSectionid", "nBundleid", "cFilename", "cFiletype", "cStatus", "cIsindex", "nCreateId", "dCreateDt") VALUES
    (pubSec,   folder, 'a1.pdf', 'pdf', 'C', false, uA,   '2001-03-01 00:10'),
    (pubSec,   NULL,   'a2.pdf', 'pdf', 'C', false, uA,   '2001-03-01 09:00'),
    (pubSec,   folder, 'a3.pdf', 'pdf', 'C', false, uA,   '2001-03-01 09:30'),
    (pubSec,   NULL,   'a0.pdf', 'pdf', 'C', false, uA,   '2001-02-28 23:50'),
    (pubSec,   NULL,   'd0.pdf', 'pdf', 'C', false, uAI,  '2001-02-28 22:00'),
    (pubSec,   NULL,   'b1.pdf', 'pdf', 'C', false, uB,   '2001-03-01 10:00'),
    (pubSec,   NULL,   'n1.pdf', 'pdf', 'C', false, NULL, '2001-02-27 08:00'),
    (privSec,  NULL,   'p.pdf',  'pdf', 'C', false, uB,   '2001-03-01 09:40'),
    (plainSec, NULL,   'm.pdf',  'pdf', 'C', false, uB,   '2001-03-01 09:41'),
    (pubSec,   NULL,   'd.pdf',  'pdf', 'D', false, uB,   '2001-03-01 09:42'),
    (pubSec,   NULL,   'i.pdf',  'pdf', 'C', true,  uB,   '2001-03-01 09:43'),
    (pubSec,   gen_random_uuid(), 'o.pdf', 'pdf', 'C', false, uB, '2001-03-01 09:44'),
    (otherSec, NULL,   'x.pdf',  'pdf', 'C', false, uB,   '2001-03-01 09:45');

  -- Case roles (CaseRoleLog.dUpdateDt is server-local): create by team A's Case Admin 11:00, create by the super admin
  -- 11:05, save by Eve 11:10, reset by no user 11:20; another case 11:30.
  INSERT INTO "CaseRoleLog" ("nCaseid", "nRoleid", "cRole", "cAction", "jAdded", "jRemoved", "nUpdateid", "dUpdateDt") VALUES
    (cs, gen_random_uuid(), 'Witness', 'create', '[]', '[]', uLead, '2001-03-01 11:00'),
    (cs, gen_random_uuid(), 'Judge',   'create', '[]', '[]', uSam,  '2001-03-01 11:05'),
    (cs, gen_random_uuid(), 'Witness', 'save',   '[]', '[]', uEve,  '2001-03-01 11:10'),
    (cs, gen_random_uuid(), 'Expert',  'reset',  '[]', '[]', uNone, '2001-03-01 11:20'),
    (oc, gen_random_uuid(), 'Other',   'create', '[]', '[]', uSam,  '2001-03-01 11:30');

  -- Person permissions (dLogDt timestamptz, written here in the session zone): Ann 12:00:10 + 12:00:40 (catalogue and
  -- permission log, one minute: ONE row) and 12:05; Bob 12:10; Bob by the ghost 12:12; Cat by team A's Case Admin
  -- 12:15; Dan 12:20; a person who is no user 12:25; Bob in another case 12:30. The rest by the super admin.
  INSERT INTO "UserCatalogueOverrideLog" ("nCaseid", "nUserid", "cKey", "cAction", "nMasterid", "dLogDt") VALUES
    (cs, uA,  'case.view_case', 'allow', uSam,  '2001-03-01 12:00:10'),
    (cs, uA,  'case.view_case', 'deny',  uSam,  '2001-03-01 12:05:00'),
    (cs, uAB, 'case.view_case', 'allow', uLead, '2001-03-01 12:15:00'),
    (oc, uB,  'case.view_case', 'allow', uSam,  '2001-03-01 12:30:00');
  INSERT INTO "UserPermissionOverrideLog" ("nCaseid", "nUserid", "nPMid", "cAction", "nMasterid", "dLogDt") VALUES
    (cs, uA,    1, 'allow', uSam,   '2001-03-01 12:00:40'),
    (cs, uB,    1, 'deny',  uSam,   '2001-03-01 12:10:00'),
    (cs, uB,    2, 'deny',  uGhost, '2001-03-01 12:12:00'),
    (cs, uAI,   1, 'allow', uSam,   '2001-03-01 12:20:00'),
    (cs, uNone, 1, 'allow', uSam,   '2001-03-01 12:25:00');

  -- Team permissions: A 13:00:00 + 13:00:30 (ONE row), B by team A's Case Admin 13:10, a team no longer in TeamMaster
  -- 13:30, B in another case 13:20.
  INSERT INTO "TeamCatalogueOverrideLog" ("nCaseid", "nTeamid", "cKey", "cAction", "nMasterid", "dLogDt") VALUES
    (cs, tA, 'case.view_case', 'allow', uSam, '2001-03-01 13:00:00'),
    (oc, tB, 'case.view_case', 'allow', uSam, '2001-03-01 13:20:00');
  INSERT INTO "TeamPermissionOverrideLog" ("nCaseid", "nTeamid", "nPMid", "cAction", "nMasterid", "dLogDt") VALUES
    (cs, tA,    1, 'deny',  uSam,  '2001-03-01 13:00:30'),
    (cs, tB,    1, 'allow', uLead, '2001-03-01 13:10:00'),
    (cs, tGone, 1, 'allow', uSam, '2001-03-01 13:30:00');

  -- Excel imports (dCreateDt timestamptz): 3 people 14:00, 1 person 14:10, nobody added 14:20 (no change), another
  -- case 14:30.
  INSERT INTO "CaseMemberImportLog" ("nCaseid", "nMasterid", "cRequestId", "cFile", "nRows", "nAdded", "jRows", "dCreateDt") VALUES
    (cs, uSam, gen_random_uuid(), 'people.xlsx', 4, 3, '[]', '2001-03-01 14:00'),
    (cs, uSam, gen_random_uuid(), 'one.xlsx',    1, 1, '[]', '2001-03-01 14:10'),
    (cs, uSam, gen_random_uuid(), 'none.xlsx',   2, 0, '[]', '2001-03-01 14:20'),
    (oc, uSam, gen_random_uuid(), 'other.xlsx',  1, 1, '[]', '2001-03-01 14:30');

  -- Access ends: UserLog category 22, jOther as access-limit-audit.ts writes it (cKind 'case_access_limit', nCaseid
  -- and nUserid lower-case, cResult), dCreateDt server-local, nUserid = the actor. Bob 15:00 (set), Ann 15:10
  -- (cleared), Cat 15:50 by team A's Case Admin (case id upper-case: still this case). Not changes: Ann refused 15:20,
  -- Ann failed 15:25.
  -- Not this case: 15:30. Not an access limit: a legacy category 22 row (no cKind) 15:40, the same jOther in
  -- category 21 15:45.
  INSERT INTO "UserLog" ("nLCatid", "cRemark", "dCreateDt", "jOther", "nUserid") VALUES
    (22, 'Case access limit set',     '2001-03-01 15:00', jsonb_build_object('cKind', 'case_access_limit', 'nActorid', uSam, 'nCaseid', cs, 'nUserid', uB, 'cResult', 'updated', 'cCode', 'set'), uSam),
    (22, 'Case access limit cleared', '2001-03-01 15:10', jsonb_build_object('cKind', 'case_access_limit', 'nActorid', uSam, 'nCaseid', cs, 'nUserid', uA, 'cResult', 'updated', 'cCode', 'cleared'), uSam),
    (22, 'Case access limit set',     '2001-03-01 15:50', jsonb_build_object('cKind', 'case_access_limit', 'nActorid', uLead, 'nCaseid', upper(cs::text), 'nUserid', upper(uAB::text), 'cResult', 'updated', 'cCode', 'set'), uLead),
    (22, 'Case access limit refused: self', '2001-03-01 15:20', jsonb_build_object('cKind', 'case_access_limit', 'nCaseid', cs, 'nUserid', uA, 'cResult', 'refused', 'cCode', 'self'), uSam),
    (22, 'Case access limit failed: x',     '2001-03-01 15:25', jsonb_build_object('cKind', 'case_access_limit', 'nCaseid', cs, 'nUserid', uA, 'cResult', 'failed', 'cCode', 'x'), uSam),
    (22, 'Case access limit set',     '2001-03-01 15:30', jsonb_build_object('cKind', 'case_access_limit', 'nCaseid', oc, 'nUserid', uB, 'cResult', 'updated', 'cCode', 'set'), uSam),
    (22, 'Shared',                    '2001-03-01 15:40', jsonb_build_object('nCaseid', cs, 'nUserid', uB, 'O', 'C'), uSam),
    (21, 'Case access limit set',     '2001-03-01 15:45', jsonb_build_object('cKind', 'case_access_limit', 'nCaseid', cs, 'nUserid', uB, 'cResult', 'updated', 'cCode', 'set'), uSam),
    (22, 'Case access limit set',     NULL,               jsonb_build_object('cKind', 'case_access_limit', 'nCaseid', cs, 'nUserid', uB, 'cResult', 'updated', 'cCode', 'set'), uSam),
    (22, 'Not an object',             '2001-03-01 15:55', '[1, 2]'::jsonb, uSam);

  -- ------------------------------------------------------------------ super admin: everything of this case, newest first
  allRows := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', 50));
  PERFORM pg_temp.eq('super: every change of the case, newest first, every actor named', pg_temp.texts(allRows), jsonb_build_array(
    'Lee Lead changed when Cat AB''s access ends',           -- 15:50
    'Sam Admin changed when Ann A''s access ends',           -- 15:10
    'Sam Admin changed when Bob B''s access ends',           -- 15:00
    'Sam Admin added 1 person from Excel',                   -- 14:10
    'Sam Admin added 3 people from Excel',                   -- 14:00
    'Sam Admin changed permissions for a team',              -- 13:30 (team gone)
    'Lee Lead changed permissions for the team CHG B',       -- 13:10
    'Sam Admin changed permissions for the team CHG A',      -- 13:00:30
    'Sam Admin changed permissions for someone',             -- 12:25 (no such user)
    'Sam Admin changed permissions for Dan A',               -- 12:20
    'Lee Lead changed permissions for Cat AB',               -- 12:15
    'Someone changed permissions for Bob B',                 -- 12:12 (the ghost: no such user)
    'Sam Admin changed permissions for Bob B',               -- 12:10
    'Sam Admin changed permissions for Ann A',               -- 12:05
    'Sam Admin changed permissions for Ann A',               -- 12:00:40
    'Someone reset the role Expert',                         -- 11:20
    'Eve changed the role Witness',                          -- 11:10
    'Sam Admin created the role Judge',                      -- 11:05
    'Lee Lead created the role Witness',                     -- 11:00
    'Bob B added 1 document',                                -- 10:00
    'Ann A added 3 documents',                               -- 09:30
    'Ann A added 1 document',                                -- 02-28 23:50
    'Dan A added 1 document',                                -- 02-28 22:00
    'Someone added 1 document'));                            -- 02-27 08:00 (no creator)
  PERFORM pg_temp.ok('super: newest first by dWhen', pg_temp.newest_first(allRows));
  PERFORM pg_temp.ok('super: every cId once', pg_temp.ids_unique(allRows));

  -- dWhen: server-local wall times come back with the server's zone attached (Asia/Kolkata = UTC+05:30).
  PERFORM pg_temp.ok('dWhen of a document = its server-local time in the server zone (10:00 IST = 04:30 UTC)',
    pg_temp.when_of(allRows, 'Bob B added 1 document') = '2001-03-01 04:30:00+00'::timestamptz);
  PERFORM pg_temp.ok('dWhen of a document group = its latest document (09:30 IST)',
    pg_temp.when_of(allRows, 'Ann A added 3 documents') = '2001-03-01 04:00:00+00'::timestamptz);
  PERFORM pg_temp.ok('dWhen of a role change = its server-local time (11:00 IST = 05:30 UTC)',
    pg_temp.when_of(allRows, 'Lee Lead created the role Witness') = '2001-03-01 05:30:00+00'::timestamptz);
  PERFORM pg_temp.ok('dWhen of an access end = its server-local time (15:00 IST = 09:30 UTC)',
    pg_temp.when_of(allRows, 'Sam Admin changed when Bob B''s access ends') = '2001-03-01 09:30:00+00'::timestamptz);
  PERFORM pg_temp.ok('dWhen of a grouped permission change = the latest in its minute (12:00:40 IST)',
    (SELECT (e ->> 'dWhen')::timestamptz FROM jsonb_array_elements(allRows) e
      WHERE e ->> 'cText' = 'Sam Admin changed permissions for Ann A' ORDER BY 1 LIMIT 1) = '2001-03-01 06:30:40+00'::timestamptz);
  PERFORM pg_temp.ok('dWhen of an import (timestamptz) unchanged (14:00 IST)',
    pg_temp.when_of(allRows, 'Sam Admin added 3 people from Excel') = '2001-03-01 08:30:00+00'::timestamptz);
  -- cId: unique, stable, and the kind first. coreapi's second team filter reads the third part of a person, team or
  -- access-end id (the person or the team), so its shape is pinned here.
  PERFORM pg_temp.eq('cId of a document group = documents:<creator>:<server-local day>',
    to_jsonb(pg_temp.id_of(allRows, 'Ann A added 3 documents')), to_jsonb('documents:' || uA || ':2001-03-01'));
  PERFORM pg_temp.eq('cId of a document group with no creator', to_jsonb(pg_temp.id_of(allRows, 'Someone added 1 document')),
    '"documents:none:2001-02-27"');
  PERFORM pg_temp.ok('cId of a role change = role:<log id>',
    pg_temp.id_of(allRows, 'Lee Lead created the role Witness') =
      (SELECT 'role:' || "nLogid" FROM "CaseRoleLog" WHERE "nCaseid" = cs AND "cRole" = 'Witness' AND "cAction" = 'create'));
  PERFORM pg_temp.eq('cId of a person permission change = person-permissions:<actor>:<person>:<UTC minute>',
    to_jsonb(pg_temp.id_of(allRows, 'Sam Admin changed permissions for Bob B')),
    to_jsonb('person-permissions:' || uSam || ':' || uB || ':200103010640'));
  PERFORM pg_temp.eq('super view unchanged: an actor who is no user is "Someone" but keeps the id in the cId',
    to_jsonb(pg_temp.id_of(allRows, 'Someone changed permissions for Bob B')),
    to_jsonb('person-permissions:' || uGhost || ':' || uB || ':200103010642'));
  PERFORM pg_temp.eq('cId of a team permission change = team-permissions:<actor>:<team>:<UTC minute>',
    to_jsonb(pg_temp.id_of(allRows, 'Lee Lead changed permissions for the team CHG B')),
    to_jsonb('team-permissions:' || uLead || ':' || tB || ':200103010740'));
  PERFORM pg_temp.ok('cId of an access end = access-end:<log id>:<person> (the person lower-case)',
    pg_temp.id_of(allRows, 'Lee Lead changed when Cat AB''s access ends') =
      (SELECT 'access-end:' || "nLogid" || ':' || uAB FROM "UserLog" WHERE "jOther" ->> 'nUserid' = upper(uAB::text)));
  PERFORM pg_temp.ok('cId of an import = people-import:<log id>',
    pg_temp.id_of(allRows, 'Sam Admin added 3 people from Excel') =
      (SELECT 'people-import:' || "nLogid" FROM "CaseMemberImportLog" WHERE "nCaseid" = cs AND "nAdded" = 3));

  -- The same rows read with the server in another zone: dWhen follows the zone the wall times were written in.
  SET LOCAL TimeZone = 'UTC';
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', 50));
  PERFORM pg_temp.ok('server zone UTC: the same document wall time 10:00 is 10:00 UTC',
    pg_temp.when_of(s, 'Bob B added 1 document') = '2001-03-01 10:00:00+00'::timestamptz);
  SET LOCAL TimeZone = 'Asia/Kolkata';

  -- ------------------------------------------------------------------ the default and the cap
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true));
  PERFORM pg_temp.eq('no nLimit: the newest 8', s, (SELECT jsonb_agg(e ORDER BY i) FROM jsonb_array_elements(allRows) WITH ORDINALITY t(e, i) WHERE i <= 8));
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', 3));
  PERFORM pg_temp.eq('nLimit 3: the newest 3', s, (SELECT jsonb_agg(e ORDER BY i) FROM jsonb_array_elements(allRows) WITH ORDINALITY t(e, i) WHERE i <= 3));
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', '5'));
  PERFORM pg_temp.eq('nLimit as text 5: the newest 5', to_jsonb(jsonb_array_length(s)), '5');
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', 1));
  PERFORM pg_temp.eq('nLimit 1: the newest only', pg_temp.texts(s), '["Lee Lead changed when Cat AB''s access ends"]');
  PERFORM pg_temp.eq('nLimit 0, -1, 2.5, "abc", null, true, "": 8 each',
    (SELECT jsonb_agg(jsonb_array_length(pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true) || jsonb_build_object('nLimit', v))))
       FROM unnest(ARRAY['0', '-1', '2.5', '"abc"', 'null', 'true', '""']) v0, LATERAL (SELECT v0::jsonb AS v) x),
    '[8, 8, 8, 8, 8, 8, 8]');

  -- ------------------------------------------------------------------ team B (Case Admin of B)
  teamB := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', false, 'jTeams', jsonb_build_array(tB), 'nLimit', 50));
  -- The actor rule first (task review fix 1): team B never learns team A's people or what they did.
  PERFORM pg_temp.ok('team B: Ann''s 3 uploads (Ann is on A only) read exactly "Someone added 3 documents"',
    pg_temp.texts(teamB) @> '["Someone added 3 documents"]' AND NOT (pg_temp.texts(teamB)::text ~ 'Ann A'));
  PERFORM pg_temp.eq('team B: the cId of Ann''s uploads carries "none", not her id',
    to_jsonb(pg_temp.id_of(teamB, 'Someone added 3 documents')), '"documents:none:2001-03-01"');
  PERFORM pg_temp.ok('team B: team A''s Case Admin creating a role reads "Someone created the role Witness"',
    pg_temp.texts(teamB) @> '["Someone created the role Witness"]' AND NOT (pg_temp.texts(teamB)::text ~ 'Lee Lead'));
  PERFORM pg_temp.eq('team B: Cat (A and B) changed by team A''s Case Admin = "Someone changed permissions for Cat AB", cId with none',
    to_jsonb(pg_temp.id_of(teamB, 'Someone changed permissions for Cat AB')),
    to_jsonb('person-permissions:none:' || uAB || ':200103010645'));
  PERFORM pg_temp.ok('team B: team A''s Case Admin changing Cat''s access end = "Someone changed when Cat AB''s access ends"',
    pg_temp.texts(teamB) @> '["Someone changed when Cat AB''s access ends"]');
  PERFORM pg_temp.eq('team B: team A''s Case Admin changing team B''s permissions = Someone, cId with none',
    to_jsonb(pg_temp.id_of(teamB, 'Someone changed permissions for the team CHG B')),
    to_jsonb('team-permissions:none:' || tB || ':200103010740'));
  PERFORM pg_temp.ok('team B: a super admin actor (Sam Admin, on no team) is named',
    pg_temp.texts(teamB) @> '["Sam Admin changed permissions for Bob B", "Sam Admin created the role Judge", "Sam Admin changed when Bob B''s access ends"]');
  PERFORM pg_temp.ok('team B: an actor who is on no team and no super admin (Eve) is Someone',
    pg_temp.texts(teamB) @> '["Someone changed the role Witness"]' AND NOT (pg_temp.texts(teamB)::text ~ 'Eve'));
  PERFORM pg_temp.eq('team B: an active member of B who is no user is Someone, and "none" in the cId',
    to_jsonb(pg_temp.id_of(teamB, 'Someone changed permissions for Bob B')),
    to_jsonb('person-permissions:none:' || uB || ':200103010642'));
  PERFORM pg_temp.eq('team B: two unnamed uploaders on one day (Ann 23:50 and Dan, inactive on B, 22:00 on 02-28) = one row, counts summed',
    (SELECT jsonb_agg(jsonb_build_array(e ->> 'cId', e ->> 'cText')) FROM jsonb_array_elements(teamB) e WHERE e ->> 'cId' LIKE 'documents:%:2001-02-28'),
    '[["documents:none:2001-02-28", "Someone added 2 documents"]]');
  PERFORM pg_temp.ok('team B: the merged row''s dWhen = its latest document (02-28 23:50 IST = 18:20 UTC)',
    pg_temp.when_of(teamB, 'Someone added 2 documents') = '2001-02-28 18:20:00+00'::timestamptz);
  PERFORM pg_temp.ok('team B: no id of an unnamed actor anywhere in the answer (Ann, Dan, Lee, Eve, the ghost)',
    NOT (teamB::text ~* (uA || '|' || uAI || '|' || uLead || '|' || uEve || '|' || uGhost)));
  PERFORM pg_temp.eq('team B: own people and team, the case-level rows; no import, no team A, no Ann, no Dan', pg_temp.texts(teamB),
    jsonb_build_array(
      'Someone changed when Cat AB''s access ends',          -- 15:50 Cat is on A AND B: shown to B; Lee is not named
      'Sam Admin changed when Bob B''s access ends',         -- 15:00
      'Someone changed permissions for the team CHG B',      -- 13:10 by Lee
      'Someone changed permissions for Cat AB',              -- 12:15 by Lee
      'Someone changed permissions for Bob B',               -- 12:12 by the ghost
      'Sam Admin changed permissions for Bob B',             -- 12:10
      'Someone reset the role Expert',                       -- 11:20
      'Someone changed the role Witness',                    -- 11:10 by Eve
      'Sam Admin created the role Judge',                    -- 11:05
      'Someone created the role Witness',                    -- 11:00 by Lee
      'Bob B added 1 document',                              -- 10:00
      'Someone added 3 documents',                           -- 09:30 Ann
      'Someone added 2 documents',                           -- 02-28 23:50 Ann + Dan
      'Someone added 1 document'));                          -- 02-27 no creator
  PERFORM pg_temp.ok('team B: newest first, every cId once', pg_temp.newest_first(teamB) AND pg_temp.ids_unique(teamB));
  PERFORM pg_temp.ok('team B: a team A person''s permission change is not returned',
    NOT pg_temp.texts(teamB) @> '["Sam Admin changed permissions for Ann A"]');
  PERFORM pg_temp.ok('team B: an INACTIVE member of B (Dan, active on A only) is not shown',
    NOT pg_temp.texts(teamB) @> '["Sam Admin changed permissions for Dan A"]');
  PERFORM pg_temp.ok('team B: Ann''s active B row in ANOTHER case does not show her',
    NOT pg_temp.texts(teamB) @> '["Sam Admin changed when Ann A''s access ends"]');
  PERFORM pg_temp.ok('team B: no Excel import row', NOT (pg_temp.texts(teamB)::text ~ 'from Excel'));
  PERFORM pg_temp.ok('team B: no other team''s row (A, or a team gone)',
    NOT (pg_temp.texts(teamB)::text ~ 'team CHG A|for a team'));

  -- Team A.
  teamA := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', false, 'jTeams', jsonb_build_array(tA), 'nLimit', 50));
  PERFORM pg_temp.ok('team A and the super admin: team A''s Case Admin is named on the role change',
    pg_temp.texts(teamA) @> '["Lee Lead created the role Witness"]' AND pg_temp.texts(allRows) @> '["Lee Lead created the role Witness"]');
  PERFORM pg_temp.eq('team A: Bob''s upload (Bob is on B only) = "Someone added 1 document", cId with none',
    to_jsonb(pg_temp.id_of(teamA, 'Someone added 1 document')), '"documents:none:2001-03-01"');
  PERFORM pg_temp.ok('team A: no id of an unnamed actor anywhere in the answer (Bob, Eve, the ghost)',
    NOT (teamA::text ~* (uB || '|' || uEve || '|' || uGhost)));
  PERFORM pg_temp.eq('team A: Ann, Cat, Dan and team A; never Bob, team B or the import', pg_temp.texts(teamA),
    jsonb_build_array(
      'Lee Lead changed when Cat AB''s access ends',         -- 15:50
      'Sam Admin changed when Ann A''s access ends',         -- 15:10
      'Sam Admin changed permissions for the team CHG A',    -- 13:00:30
      'Sam Admin changed permissions for Dan A',             -- 12:20
      'Lee Lead changed permissions for Cat AB',             -- 12:15
      'Sam Admin changed permissions for Ann A',             -- 12:05
      'Sam Admin changed permissions for Ann A',             -- 12:00:40
      'Someone reset the role Expert',                       -- 11:20
      'Someone changed the role Witness',                    -- 11:10 by Eve
      'Sam Admin created the role Judge',                    -- 11:05
      'Lee Lead created the role Witness',                   -- 11:00
      'Someone added 1 document',                            -- 10:00 Bob
      'Ann A added 3 documents',                             -- 09:30
      'Ann A added 1 document',                              -- 02-28 23:50
      'Dan A added 1 document',                              -- 02-28 22:00 (Dan is active on A)
      'Someone added 1 document'));                          -- 02-27 no creator

  -- Teams A and B together: both teams' rows and people named, still no import, no team that is gone, and Eve and the
  -- ghost unnamed.
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', false, 'jTeams', jsonb_build_array(tA, tB), 'nLimit', 50));
  PERFORM pg_temp.eq('teams A and B: everything but the imports, the person who is no user and the team gone', pg_temp.texts(s),
    jsonb_build_array(
      'Lee Lead changed when Cat AB''s access ends',
      'Sam Admin changed when Ann A''s access ends',
      'Sam Admin changed when Bob B''s access ends',
      'Lee Lead changed permissions for the team CHG B',
      'Sam Admin changed permissions for the team CHG A',
      'Sam Admin changed permissions for Dan A',
      'Lee Lead changed permissions for Cat AB',
      'Someone changed permissions for Bob B',
      'Sam Admin changed permissions for Bob B',
      'Sam Admin changed permissions for Ann A',
      'Sam Admin changed permissions for Ann A',
      'Someone reset the role Expert',
      'Someone changed the role Witness',
      'Sam Admin created the role Judge',
      'Lee Lead created the role Witness',
      'Bob B added 1 document',
      'Ann A added 3 documents',
      'Ann A added 1 document',
      'Dan A added 1 document',
      'Someone added 1 document'));
  PERFORM pg_temp.eq('teams A and B: the named uploaders keep their own rows and ids',
    (SELECT jsonb_agg(e ->> 'cId' ORDER BY e ->> 'cId') FROM jsonb_array_elements(s) e WHERE e ->> 'cId' LIKE 'documents:%'),
    (SELECT jsonb_agg(x ORDER BY x) FROM unnest(ARRAY['documents:' || uB || ':2001-03-01', 'documents:' || uA || ':2001-03-01',
      'documents:' || uA || ':2001-02-28', 'documents:' || uAI || ':2001-02-28', 'documents:none:2001-02-27']) x));

  -- jTeams as JSON text (QueryBuilder sends j-params as text).
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', false, 'jTeams', jsonb_build_array(tB)::text, 'nLimit', 50));
  PERFORM pg_temp.eq('jTeams as text = jTeams as an array', s, teamB);

  -- Fail closed: no bSuper = a team view; no, empty or another case's teams = the case-level rows only.
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'jTeams', jsonb_build_array(tB), 'nLimit', 50));
  PERFORM pg_temp.eq('no bSuper: treated as a team view', s, teamB);
  caseOnly := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', false, 'jTeams', '[]'::jsonb, 'nLimit', 50));
  PERFORM pg_temp.eq('empty jTeams, not super: the documents and roles only; only the super admin named', pg_temp.texts(caseOnly),
    jsonb_build_array(
      'Someone reset the role Expert',
      'Someone changed the role Witness',
      'Sam Admin created the role Judge',
      'Someone created the role Witness',
      'Someone added 4 documents',                           -- 03-01: Ann 3 + Bob 1, both unnamed
      'Someone added 2 documents',                           -- 02-28: Ann 1 + Dan 1
      'Someone added 1 document'));                          -- 02-27: no creator
  PERFORM pg_temp.ok('empty jTeams: no user id anywhere in the answer',
    NOT (caseOnly::text ~* (uA || '|' || uB || '|' || uAB || '|' || uAI || '|' || uLead || '|' || uEve || '|' || uSam || '|' || uGhost)));
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', false, 'nLimit', 50));
  PERFORM pg_temp.eq('no jTeams, not super: the documents and roles only', s, caseOnly);
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'nLimit', 50));
  PERFORM pg_temp.eq('nothing but the case: the documents and roles only', s, caseOnly);
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', false, 'jTeams', '{"x": 1}'::jsonb, 'nLimit', 50));
  PERFORM pg_temp.eq('jTeams not an array: the documents and roles only', s, caseOnly);
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', false, 'jTeams', jsonb_build_array(gen_random_uuid()), 'nLimit', 50));
  PERFORM pg_temp.eq('a team that is not in the case: the documents and roles only', s, caseOnly);

  -- Another case: its own rows only, none of this case's. Its team permission row names a team of THIS case (bad
  -- data): the name is not borrowed from another case.
  s := pg_temp.chg(jsonb_build_object('nCaseid', oc, 'bSuper', true, 'nLimit', 50));
  PERFORM pg_temp.eq('the other case: its own rows only', pg_temp.texts(s), jsonb_build_array(
    'Sam Admin changed when Bob B''s access ends',           -- 15:30
    'Sam Admin added 1 person from Excel',                   -- 14:30
    'Sam Admin changed permissions for a team',              -- 13:20
    'Sam Admin changed permissions for Bob B',               -- 12:30
    'Sam Admin created the role Other',                      -- 11:30
    'Bob B added 1 document'));                              -- 09:45
  PERFORM pg_temp.eq('no case: no rows', pg_temp.chg(jsonb_build_object('bSuper', true)), '[]');

  -- Final review FI3: uploads count only files the caller can open (S1's et_case_home_visible_docs). The viewer has
  -- the folder of a1 and a3 hidden ("BMPermission") and Bob's b1 hidden ("BDPermission").
  SELECT bd."nBundledetailid" INTO b1 FROM "BundleDetail" bd WHERE bd."nSectionid" = pubSec AND bd."cFilename" = 'b1.pdf';
  INSERT INTO "BMPermission" ("nBMPid", "nBundleid", "nUserid") VALUES (gen_random_uuid(), folder, viewer);
  INSERT INTO "BDPermission" ("nBDPid", "nBundledetailid", "nUserid") VALUES (gen_random_uuid(), b1, viewer);
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', 50, 'nMasterid', viewer));
  PERFORM pg_temp.eq('FI3: Ann''s 03-01 uploads count only the one outside the hidden folder (a2, 09:00 IST)',
    (SELECT jsonb_build_array(e -> 'cText', (e ->> 'dWhen')::timestamptz = timestamptz '2001-03-01 09:00+05:30')
       FROM jsonb_array_elements(s) e WHERE e ->> 'cId' = 'documents:' || uA || ':2001-03-01'),
    '["Ann A added 1 document", true]');
  PERFORM pg_temp.ok('FI3: Bob''s only upload is hidden from the caller: no row for it',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(s) e WHERE e ->> 'cId' = 'documents:' || uB || ':2001-03-01'));
  PERFORM pg_temp.eq('FI3: the other rows are the same',
    (SELECT jsonb_agg(e ORDER BY i) FROM jsonb_array_elements(s) WITH ORDINALITY t(e, i) WHERE e ->> 'cId' NOT LIKE 'documents:%:2001-03-01'),
    (SELECT jsonb_agg(e ORDER BY i) FROM jsonb_array_elements(allRows) WITH ORDINALITY t(e, i) WHERE e ->> 'cId' NOT LIKE 'documents:%:2001-03-01'));
  PERFORM pg_temp.eq('FI3: a caller without those hide rows still gets every upload',
    pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', 50)), allRows);
END
$changes$;

-- =====================================================================================================================
-- 2. The cap: a case with 60 role changes. nLimit at most 50, whatever is asked.
-- =====================================================================================================================
DO $cap$
DECLARE
  cs uuid := gen_random_uuid();
  s jsonb;
BEGIN
  INSERT INTO "CaseRoleLog" ("nCaseid", "nRoleid", "cRole", "cAction", "jAdded", "jRemoved", "nUpdateid", "dUpdateDt")
  SELECT cs, gen_random_uuid(), 'Role ' || n, 'save', '[]', '[]', NULL, timestamp '2002-01-01 00:00' + n * interval '1 minute'
    FROM generate_series(1, 60) n;
  PERFORM pg_temp.eq('nLimit 49, 50, 51, 1000, "99999999999": 49, 50, 50, 50, 50',
    (SELECT jsonb_agg(jsonb_array_length(pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', v))) ORDER BY i)
       FROM jsonb_array_elements('[49, 50, 51, 1000, "99999999999"]'::jsonb) WITH ORDINALITY t(v, i)),
    '[49, 50, 50, 50, 50]');
  s := pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true, 'nLimit', 50));
  PERFORM pg_temp.eq('capped at 50: the newest 50 (Role 60 down to Role 11), newest first',
    jsonb_build_array(s #> '{0,cText}', s #> '{49,cText}'), '["Someone changed the role Role 60", "Someone changed the role Role 11"]');
  PERFORM pg_temp.ok('capped at 50: newest first', pg_temp.newest_first(s));
  PERFORM pg_temp.eq('no nLimit: 8', to_jsonb(jsonb_array_length(pg_temp.chg(jsonb_build_object('nCaseid', cs, 'bSuper', true)))), '8');
END
$cap$;

-- =====================================================================================================================
-- 3. Read only: the function is STABLE (it cannot write).
-- =====================================================================================================================
DO $stable$
DECLARE raised boolean := false;
BEGIN
  PERFORM pg_temp.ok('the function is STABLE',
    (SELECT provolatile = 's' FROM pg_proc WHERE oid = 'public.et_case_overview_changes(json, refcursor)'::regprocedure));
  -- Final review FI2 (as S1's check 22): the coreapi entry point runs with jit off.
  PERFORM pg_temp.ok('FI2: the function runs with jit off',
    (SELECT coalesce(proconfig @> '{jit=off}', false) FROM pg_proc WHERE oid = 'public.et_case_overview_changes(json, refcursor)'::regprocedure));
  -- Final review FI3: no caller, no rows (fail closed).
  BEGIN
    PERFORM public.et_case_overview_changes(json_build_object('nCaseid', gen_random_uuid(), 'bSuper', true), 'cov_changes_nocaller');
  EXCEPTION WHEN raise_exception THEN
    raised := SQLERRM LIKE '%nMasterid%';
  END;
  PERFORM pg_temp.ok('FI3: no nMasterid: the function raises (fail closed)', raised);
END
$stable$;

ROLLBACK;
