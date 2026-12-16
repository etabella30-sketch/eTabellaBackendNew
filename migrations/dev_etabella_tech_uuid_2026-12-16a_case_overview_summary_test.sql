-- Test of dev_etabella_tech_uuid_2026-12-16a_case_overview_summary.sql. ISOLATED test database (etabella) only.
-- Everything runs in ONE transaction that is ROLLED BACK at the end: every fixture row (sections, documents, OCR rows,
-- a case, teams, users, facts, tasks, claims, issues, participants, marks, sessions) exists only inside it.
-- Each check prints "PASS <name>"; the first mismatch raises an exception and stops the run (psql exits non-zero).
-- Without the migration applied the first call fails: function public.et_case_overview_summary(json, refcursor) does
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

-- The summary of one call (the cursor's only row, column jSummary).
CREATE FUNCTION pg_temp.cov(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c refcursor := 'cov_summary_test'; r jsonb;
BEGIN
  PERFORM public.et_case_overview_summary(p::json, c);
  FETCH c INTO r;
  CLOSE c;
  RETURN r;
END $f$;
-- A UTC instant as the server-local wall time the tables store (timestamp without time zone).
CREATE FUNCTION pg_temp.utc(t text) RETURNS timestamp LANGUAGE sql AS $f$
  SELECT ($1 || '+00')::timestamptz AT TIME ZONE current_setting('TimeZone')
$f$;
-- The work rows keyed by team id (order-free comparison); the row count is checked separately.
CREATE FUNCTION pg_temp.by_team(work jsonb) RETURNS jsonb LANGUAGE sql AS $f$
  SELECT coalesce(jsonb_object_agg(e ->> 'nTeamid', e), '{}'::jsonb) FROM jsonb_array_elements($1) e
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
-- 1. Documents and pagination of the test case DOCKER-TEST, against et_activity_bundledata and
--    et_admin_pagination_overview (both installed on this database), plus fixture documents whose effect is known.
-- =====================================================================================================================
DO $docs$
DECLARE
  dt constant uuid := '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';   -- DOCKER-TEST
  admin uuid;
  pubSec uuid := gen_random_uuid(); privSec uuid := gen_random_uuid(); plainSec uuid := gen_random_uuid();
  folder uuid := gen_random_uuid();
  d1 uuid := gen_random_uuid(); d2 uuid := gen_random_uuid(); d3 uuid := gen_random_uuid();
  priv uuid := gen_random_uuid(); gone uuid := gen_random_uuid();
  base jsonb; s jsonb; doc jsonb; other jsonb; p jsonb;
  c1 refcursor := 'cov_ab_1'; c2 refcursor := 'cov_ab_2'; c3 refcursor := 'cov_pag'; r record;
  abTotal int; abPdf int := 0; privTotal int; privPdf int; bytesWant bigint; sections int := 0; sec uuid;
  pPdf int := 0; pNum int := 0; pUnnum int := 0; pNoTab int := 0;
BEGIN
  SELECT "nUserid" INTO admin FROM "UserMaster" WHERE "isAdmin" ORDER BY "nUserid" LIMIT 1;
  IF admin IS NULL THEN RAISE EXCEPTION 'no super admin in this database'; END IF;

  p := jsonb_build_object('nCaseid', dt, 'bSuper', true, 'jTeams', '[]'::jsonb, 'cDay', '2001-03-01', 'cTz', 'UTC');
  base := pg_temp.cov(p);

  INSERT INTO "SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype", "nUserid") VALUES
    (pubSec,   dt, 'COV test bundle',         'MB', NULL),
    (privSec,  dt, 'COV test private bundle', 'MB', admin),    -- private: SectionMaster.nUserid is set
    (plainSec, dt, 'COV test other section',  'M',  NULL);     -- not a Master Bundle section
  INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "cBundlename") VALUES (folder, pubSec, 'COV folder');
  INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cFilename", "cFiletype", "cFilesize",
                              "cStatus", "cIsindex", "cTab", "cRefpage", "dCreateDt") VALUES
    -- In scope (6): 3 PDFs (d1 paginated; d2 not paginated; d3 not paginated, no tab) and 3 others.
    -- Bytes 1000 + 2500 + 10 = 3510 ('12 KB' and NULL are not numbers and count 0).
    (d1, pubSec, folder, 'cov-1.pdf',  'pdf',  '1000',  'C', false, 'A1', '1-3', pg_temp.utc('2001-02-28 12:00')),
    (d2, pubSec, NULL,   'cov-2.pdf',  'PDF',  '2500',  'C', false, 'A2', NULL,  pg_temp.utc('2001-03-01 10:59')),
    (d3, pubSec, folder, 'cov-3.pdf',  'Pdf',  '12 KB', 'C', false, NULL, '',    pg_temp.utc('2001-03-01 11:00')),
    (gen_random_uuid(), pubSec, folder, 'cov-4.xlsx', 'xlsx', NULL, 'C', false, 'A4', NULL, pg_temp.utc('2001-02-28 10:59')),
    (gen_random_uuid(), pubSec, NULL,   'cov-5.docx', 'docx', '0',  'C', false, ' ',  NULL, pg_temp.utc('2001-03-01 15:00')),
    (gen_random_uuid(), pubSec, NULL,   'cov-6.png',  'png',  '10', 'C', false, 'A6', NULL,
       (now() + interval '1 day') AT TIME ZONE current_setting('TimeZone')),           -- dated in the future
    -- Out of scope: private section, folder gone, index file, not live, not a Master Bundle section.
    (priv, privSec, NULL, 'private.pdf', 'pdf', '999999999', 'C', false, 'P1', NULL, pg_temp.utc('2001-03-01 05:00')),
    (gen_random_uuid(), pubSec, gen_random_uuid(), 'orphan.pdf', 'pdf', '777', 'C', false, 'O1', NULL, pg_temp.utc('2001-03-01 05:00')),
    (gen_random_uuid(), pubSec, NULL, 'index.pdf',   'pdf', '555', 'C', true,  'I1', NULL, pg_temp.utc('2001-03-01 05:00')),
    (gone,              pubSec, NULL, 'deleted.pdf', 'pdf', '333', 'D', false, 'X1', NULL, pg_temp.utc('2001-03-01 05:00')),
    (gen_random_uuid(), plainSec, NULL, 'plain.pdf', 'pdf', '111', 'C', false, 'M1', NULL, pg_temp.utc('2001-03-01 05:00'));
  -- OCR: d1 failed, then succeeded (not failed); d2 succeeded, then failed; d3 failed; the private and the deleted
  -- file failed (out of scope). Failed in scope: d2, d3.
  INSERT INTO "OCRLog" ("nBundledetailid", "nCaseid", "cStatus", "dCreateDt") VALUES
    (d1,   dt, 'F', pg_temp.utc('2001-03-02 10:00')), (d1, dt, 'C', pg_temp.utc('2001-03-02 11:00')),
    (d2,   dt, 'C', pg_temp.utc('2001-03-02 10:00')), (d2, dt, 'F', pg_temp.utc('2001-03-02 11:00')),
    (d3,   dt, 'F', pg_temp.utc('2001-03-02 10:00')),
    (priv, dt, 'F', pg_temp.utc('2001-03-02 10:00')),
    (gone, dt, 'F', pg_temp.utc('2001-03-02 10:00'));

  s := pg_temp.cov(p);
  doc := s -> 'documents';

  -- documents.total / pdf / other against et_activity_bundledata minus the documents in private sections.
  PERFORM public.et_activity_bundledata(json_build_object('nCaseid', dt), c1, c2);
  LOOP
    FETCH c1 INTO r; EXIT WHEN NOT FOUND;
    IF r."cType" = 'PDF' THEN abPdf := r."nTotal"; END IF;
  END LOOP;
  FETCH c2 INTO r; abTotal := r."nBDids";
  CLOSE c1; CLOSE c2;
  SELECT count(*), count(*) FILTER (WHERE upper(trim(bd."cFiletype")) = 'PDF') INTO privTotal, privPdf
    FROM "BundleDetail" bd
    JOIN "SectionMaster" sm ON sm."nSectionid" = bd."nSectionid" AND sm."cFoldertype" = 'MB'
    LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
   WHERE sm."nCaseid" = dt AND sm."nUserid" IS NOT NULL AND bd."cStatus" = 'C' AND bd."cIsindex" = false
     AND (bd."nBundleid" IS NULL OR bm."nBundleid" IS NOT NULL);
  PERFORM pg_temp.ok('the case has a document in a private section (the fixture)', privTotal >= 1);
  PERFORM pg_temp.eq('documents.total = et_activity_bundledata total - private', doc -> 'total', to_jsonb(abTotal - privTotal));
  PERFORM pg_temp.eq('documents.pdf = et_activity_bundledata PDF - private PDF', doc -> 'pdf', to_jsonb(abPdf - privPdf));
  PERFORM pg_temp.eq('documents.other = the rest', doc -> 'other', to_jsonb((abTotal - privTotal) - (abPdf - privPdf)));
  PERFORM pg_temp.eq('the fixture adds 6 documents: 3 PDF, 3 other',
    jsonb_build_array(doc -> 'total', doc -> 'pdf', doc -> 'other'),
    jsonb_build_array((base #>> '{documents,total}')::int + 6, (base #>> '{documents,pdf}')::int + 3,
                      (base #>> '{documents,other}')::int + 3));

  -- documents.bytes against an independent sum (cFilesize parsed as et_case_bundle_sizes does).
  SELECT coalesce(sum(CASE WHEN bd."cFilesize" ~ '^[0-9]+(\.[0-9]+)?$' THEN bd."cFilesize"::numeric ELSE 0 END), 0)::bigint
    INTO bytesWant
    FROM "BundleDetail" bd
    JOIN "SectionMaster" sm ON sm."nSectionid" = bd."nSectionid" AND sm."cFoldertype" = 'MB'
    LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
   WHERE sm."nCaseid" = dt AND sm."nUserid" IS NULL AND bd."cStatus" = 'C' AND bd."cIsindex" = false
     AND (bd."nBundleid" IS NULL OR bm."nBundleid" IS NOT NULL);
  PERFORM pg_temp.eq('documents.bytes = sum of cFilesize in scope', doc -> 'bytes', to_jsonb(bytesWant));
  PERFORM pg_temp.eq('the fixture adds 3510 bytes', doc -> 'bytes', to_jsonb((base #>> '{documents,bytes}')::bigint + 3510));

  PERFORM pg_temp.eq('documents.failed: the latest OCR row is F (fixture adds 2)', doc -> 'failed',
    to_jsonb((base #>> '{documents,failed}')::int + 2));

  -- addedToday: the day in the given zone. 2001-03-01 in UTC = d2, d3, cov-5; in Auckland (UTC+13) = d1, d2.
  PERFORM pg_temp.eq('addedToday 2001-03-01 UTC', doc -> 'addedToday', '3');
  other := pg_temp.cov(p || '{"cTz": "Pacific/Auckland"}');
  PERFORM pg_temp.eq('addedToday 2001-03-01 Pacific/Auckland', other #> '{documents,addedToday}', '2');
  other := pg_temp.cov(p || jsonb_build_object('cDay', to_char(now() AT TIME ZONE 'UTC' + interval '1 day', 'YYYY-MM-DD')));
  PERFORM pg_temp.eq('addedToday leaves out a document dated after now', other #> '{documents,addedToday}', '0');
  other := pg_temp.cov(p - 'cDay' - 'cTz');
  PERFORM pg_temp.eq('no day given: addedToday 0, the rest unchanged', other,
    jsonb_set(s, '{documents,addedToday}', '0'));

  -- pagination = the sum of et_admin_pagination_overview over the case's non-private MB sections.
  FOR sec IN SELECT "nSectionid" FROM "SectionMaster" WHERE "nCaseid" = dt AND "cFoldertype" = 'MB' AND "nUserid" IS NULL LOOP
    PERFORM public.et_admin_pagination_overview(json_build_object('nMasterid', admin, 'nCaseid', dt, 'nSectionid', sec), c3);
    FETCH c3 INTO r;
    CLOSE c3;
    IF r.msg <> 1 THEN RAISE EXCEPTION 'et_admin_pagination_overview refused section %', sec; END IF;
    pPdf := pPdf + r."nPdf"; pNum := pNum + r."nNumbered"; pUnnum := pUnnum + r."nUnnumbered"; pNoTab := pNoTab + r."nNoTab";
    sections := sections + 1;
  END LOOP;
  PERFORM pg_temp.ok('at least two non-private MB sections (the case''s and the fixture''s)', sections >= 2);
  PERFORM pg_temp.eq('pagination = sum of et_admin_pagination_overview', s -> 'pagination',
    jsonb_build_object('pdf', pPdf, 'paginated', pNum, 'notPaginated', pUnnum, 'noTab', pNoTab));
  PERFORM pg_temp.eq('the fixture adds pagination pdf 3, paginated 1, not paginated 2, no tab 1', s -> 'pagination',
    jsonb_build_object('pdf', (base #>> '{pagination,pdf}')::int + 3, 'paginated', (base #>> '{pagination,paginated}')::int + 1,
                       'notPaginated', (base #>> '{pagination,notPaginated}')::int + 2, 'noTab', (base #>> '{pagination,noTab}')::int + 1));
END
$docs$;

-- =====================================================================================================================
-- 2. Work, people and realtime on a fixture case: teams A, B, C (and D with only an inactive member).
--    UA (A), UB (B), UAB (A and B), UX (B, not active; active on B in ANOTHER case), UC (C).
-- =====================================================================================================================
DO $work$
DECLARE
  cs uuid := gen_random_uuid(); oc uuid := gen_random_uuid();          -- the case, another case
  tA uuid := gen_random_uuid(); tB uuid := gen_random_uuid(); tC uuid := gen_random_uuid(); tD uuid := gen_random_uuid();
  uA uuid := gen_random_uuid(); uB uuid := gen_random_uuid(); uAB uuid := gen_random_uuid();
  uX uuid := gen_random_uuid(); uC uuid := gen_random_uuid();
  uE uuid := gen_random_uuid(); uS uuid := gen_random_uuid(); uF uuid := gen_random_uuid();
  k1 uuid := gen_random_uuid(); k2 uuid := gen_random_uuid(); k3 uuid := gen_random_uuid(); k4 uuid := gen_random_uuid();
  claimIn uuid := gen_random_uuid(); claimOther uuid := gen_random_uuid();
  otherCaseTeam uuid;
  base jsonb; s jsonb; wantA jsonb; wantB jsonb; wantC jsonb; zero jsonb; rt jsonb;
BEGIN
  base := jsonb_build_object('nCaseid', cs, 'cDay', '2026-12-16', 'cTz', 'UTC');
  zero := jsonb_build_object('facts', 0, 'qfacts', 0, 'issues', 0, 'claims', 0, 'tasksOpen', 0, 'tasksAll', 0,
                             'tasksOverdue', 0, 'participants', 0, 'marks', 0);

  INSERT INTO "CaseMaster" ("nCaseid", "cCasename") VALUES (cs, 'COV test case'), (oc, 'COV other case');
  INSERT INTO "TeamMaster" ("nTeamid", "nCaseid", "cTeamname") VALUES
    (tA, cs, 'COV A'), (tB, cs, 'COV B'), (tC, cs, 'COV C'), (tD, cs, 'COV D');
  INSERT INTO "UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "dLastlogindt") VALUES
    (uA,  'Cov', 'A',  'cov-a@test.invalid',  localtimestamp - interval '1 day'),
    (uB,  'Cov', 'B',  'cov-b@test.invalid',  localtimestamp - interval '10 days'),
    (uAB, 'Cov', 'AB', 'cov-ab@test.invalid', localtimestamp - interval '2 days'),
    (uX,  'Cov', 'X',  'cov-x@test.invalid',  localtimestamp - interval '1 hour'),
    (uC,  'Cov', 'C',  'cov-c@test.invalid',  NULL);
  INSERT INTO "TeamRelation" ("nCaseid", "nTeamid", "nUserid", "cStatus") VALUES
    (cs, tA, uA, 'A'), (cs, tB, uB, 'A'), (cs, tA, uAB, 'A'), (cs, tB, uAB, 'A'),
    (cs, tB, uX, 'I'), (cs, tD, uX, 'I'), (cs, tC, uC, 'A'),
    (oc, tB, uX, 'A');                                         -- active, but in another case

  -- Facts: UA 1, UB 2, UAB 1, UX 1 (not active: nobody's); QFacts: UB 1; UA 1 more in another case.
  INSERT INTO "FactMaster" ("nCaseid", "nUserid", "cFType") VALUES
    (cs, uA, 'F'), (cs, uB, 'F'), (cs, uB, 'F'), (cs, uAB, 'F'), (cs, uX, 'F'), (cs, uB, 'QF'), (oc, uA, 'F');
  -- Tasks by UB: open and due yesterday (overdue), done. By UC: no detail row (open), open and due tomorrow.
  INSERT INTO "TaskMaster" ("nTaskid", "nCaseid", "nUserid") VALUES (k1, cs, uB), (k2, cs, uB), (k3, cs, uC), (k4, cs, uC);
  INSERT INTO "TaskDetail" ("nTaskid", "cStatus", "dEndDt") VALUES
    (k1, 'P', localtimestamp - interval '1 day'), (k2, 'C', localtimestamp - interval '2 days'),
    (k4, 'P', localtimestamp + interval '1 day');
  -- Claims by UC: types A and NULL count, U (Unassigned) does not, another case's does not.
  INSERT INTO "IssueCategory" ("nICid", "nCaseid", "nUserid", "cICtype", "cCategory") VALUES
    (claimIn, cs, uC, 'A', 'COV claim'), (gen_random_uuid(), cs, uC, NULL, 'COV claim 2'),
    (gen_random_uuid(), cs, uC, 'U', 'Unassigned'), (claimOther, oc, uC, 'A', 'COV other claim');
  -- Issues by UC: one of the case; one with no case whose claim is in the case; one whose claim is in another case.
  INSERT INTO "RIssueMaster" ("nCaseid", "nICid", "nUserid", "cIName") VALUES
    (cs, claimIn, uC, 'COV issue'), (NULL, claimIn, uC, 'COV issue via claim'), (NULL, claimOther, uC, 'COV other issue');
  -- Participants by UC: one (type C); another contact type is not a participant.
  INSERT INTO "ContactMaster" ("nCaseid", "nUserid", "cType", "cEmail") VALUES
    (cs, uC, 'C', 'p1@test.invalid'), (cs, uC, 'U', 'p2@test.invalid');
  -- Marks by UC: one DocLink and two Quick Marks.
  INSERT INTO "DocMaster" ("nCaseid", "nUserid") VALUES (cs, uC);
  INSERT INTO "RHighlights" ("nCaseid", "nUserid") VALUES (cs, uC), (cs, uC);
  -- Sessions: published, live, draft; a demo and a deleted session (not counted); one in another case.
  INSERT INTO "RSessionMaster" ("nCaseid", "cName", "cSType", "cStatus", "isTranscript", "isUploaded", "dStartDt", "dDelDt") VALUES
    (cs, 'COV published', 'R', 'C', true,  true,  pg_temp.utc('2026-12-10 09:00'), NULL),
    (cs, 'COV live',      'R', 'R', false, false, pg_temp.utc('2026-12-15 08:00'), NULL),
    (cs, 'COV draft',     'R', 'P', true,  false, pg_temp.utc('2026-12-01 09:00'), NULL),
    (cs, 'COV demo',      'D', 'R', true,  true,  pg_temp.utc('2026-12-20 09:00'), NULL),
    (cs, 'COV deleted',   'R', 'C', true,  true,  pg_temp.utc('2026-12-25 09:00'), localtimestamp),
    (oc, 'COV other',     'R', 'R', false, false, pg_temp.utc('2026-12-30 09:00'), NULL);

  wantA := zero || jsonb_build_object('nTeamid', tA, 'facts', 2);
  wantB := zero || jsonb_build_object('nTeamid', tB, 'facts', 3, 'qfacts', 1, 'tasksAll', 2, 'tasksOpen', 1, 'tasksOverdue', 1);
  wantC := zero || jsonb_build_object('nTeamid', tC, 'issues', 2, 'claims', 2, 'tasksAll', 2, 'tasksOpen', 2,
                                      'participants', 1, 'marks', 3);

  -- Super admin: every team with an active member (A, B, C; not D). UAB counts in A and B, UX in none.
  s := pg_temp.cov(base || '{"bSuper": true}');
  PERFORM pg_temp.eq('super: three work rows', to_jsonb(jsonb_array_length(s -> 'work')), '3');
  PERFORM pg_temp.eq('super: A, B, C figures', pg_temp.by_team(s -> 'work'),
    jsonb_build_object(tA::text, wantA, tB::text, wantB, tC::text, wantC));
  PERFORM pg_temp.eq('super: signed in this week = UA, UAB', s #> '{people,signedInWeek}', '2');
  rt := jsonb_build_object('sessions', 3, 'published', 1, 'drafts', 1, 'live', 1, 'lastStart', '2026-12-15T08:00:00.000Z');
  PERFORM pg_temp.eq('realtime: demo, deleted and other case left out', s -> 'realtime', rt);
  s := pg_temp.cov(base || jsonb_build_object('bSuper', true, 'jTeams', jsonb_build_array(tB)));
  PERFORM pg_temp.eq('super ignores jTeams', pg_temp.by_team(s -> 'work'),
    jsonb_build_object(tA::text, wantA, tB::text, wantB, tC::text, wantC));

  -- Case admin of B: exactly one row, B; people of B only.
  s := pg_temp.cov(base || jsonb_build_object('bSuper', false, 'jTeams', jsonb_build_array(tB)));
  PERFORM pg_temp.eq('team B: work is exactly [B]', s -> 'work', jsonb_build_array(wantB));
  PERFORM pg_temp.eq('team B: signed in this week = UAB', s #> '{people,signedInWeek}', '1');
  PERFORM pg_temp.eq('team B: realtime is the case''s', s -> 'realtime', rt);
  s := pg_temp.cov(base || jsonb_build_object('bSuper', false, 'jTeams', jsonb_build_array(tA, tB)));
  PERFORM pg_temp.eq('teams A and B: two rows', to_jsonb(jsonb_array_length(s -> 'work')), '2');
  PERFORM pg_temp.eq('teams A and B: A and B figures', pg_temp.by_team(s -> 'work'),
    jsonb_build_object(tA::text, wantA, tB::text, wantB));
  PERFORM pg_temp.eq('teams A and B: signed in this week = UA, UAB once', s #> '{people,signedInWeek}', '2');
  s := pg_temp.cov(base || jsonb_build_object('bSuper', false, 'jTeams', jsonb_build_array(tC)));
  PERFORM pg_temp.eq('team C: work is exactly [C]', s -> 'work', jsonb_build_array(wantC));
  PERFORM pg_temp.eq('team C: never signed in', s #> '{people,signedInWeek}', '0');

  -- jTeams as JSON text (QueryBuilder sends j-params as text).
  s := pg_temp.cov(base || jsonb_build_object('bSuper', false, 'jTeams', jsonb_build_array(tB)::text));
  PERFORM pg_temp.eq('jTeams as text: work is exactly [B]', s -> 'work', jsonb_build_array(wantB));

  -- Fail closed: no bSuper = not super; no / empty / unknown teams = no work, no people.
  s := pg_temp.cov(base || jsonb_build_object('jTeams', jsonb_build_array(tB)));
  PERFORM pg_temp.eq('no bSuper: treated as a team view', s -> 'work', jsonb_build_array(wantB));
  s := pg_temp.cov(base || '{"bSuper": false}');
  PERFORM pg_temp.eq('no jTeams: no work', s -> 'work', '[]');
  PERFORM pg_temp.eq('no jTeams: nobody signed in', s #> '{people,signedInWeek}', '0');
  s := pg_temp.cov(base || '{"bSuper": false, "jTeams": []}');
  PERFORM pg_temp.eq('empty jTeams: no work', s -> 'work', '[]');
  s := pg_temp.cov(base || jsonb_build_object('bSuper', false, 'jTeams', jsonb_build_array(tD)));
  PERFORM pg_temp.eq('a team with no active member: no row', s -> 'work', '[]');
  SELECT "nTeamid" INTO otherCaseTeam FROM "TeamRelation"
   WHERE "nCaseid" = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb' AND "cStatus" = 'A' AND "nTeamid" IS NOT NULL LIMIT 1;
  s := pg_temp.cov(base || jsonb_build_object('bSuper', false, 'jTeams', jsonb_build_array(otherCaseTeam)));
  PERFORM pg_temp.eq('a team of another case: no row, nobody signed in',
    jsonb_build_array(s -> 'work', s #> '{people,signedInWeek}'), '[[], 0]');

  -- Ended case access (controller ruling 2026-12-16): not counted in signedInWeek, decided as et_case_access_ended
  -- does; their work stays the team's. All three join B and signed in an hour ago:
  -- UE access ended yesterday (left out, 1 fact still B's), US a super admin whose access "ended" (never ends for a
  -- super admin: counted), UF access ends tomorrow (counted).
  INSERT INTO "UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "dLastlogindt", "isAdmin") VALUES
    (uE, 'Cov', 'E', 'cov-e@test.invalid', localtimestamp - interval '1 hour', false),
    (uS, 'Cov', 'S', 'cov-s@test.invalid', localtimestamp - interval '1 hour', true),
    (uF, 'Cov', 'F', 'cov-f@test.invalid', localtimestamp - interval '1 hour', false);
  INSERT INTO "TeamRelation" ("nCaseid", "nTeamid", "nUserid", "cStatus", "dAccessEnd") VALUES
    (cs, tB, uE, 'A', now() - interval '1 day'), (cs, tB, uS, 'A', now() - interval '1 day'),
    (cs, tB, uF, 'A', now() + interval '1 day');
  INSERT INTO "FactMaster" ("nCaseid", "nUserid", "cFType") VALUES (cs, uE, 'F');
  s := pg_temp.cov(base || jsonb_build_object('bSuper', false, 'jTeams', jsonb_build_array(tB)));
  PERFORM pg_temp.eq('team B: an ended member is not signed in this week (UAB, US, UF)', s #> '{people,signedInWeek}', '3');
  PERFORM pg_temp.eq('team B: the ended member''s fact is still B''s', s -> 'work',
    jsonb_build_array(wantB || '{"facts": 4}'));
  s := pg_temp.cov(base || '{"bSuper": true}');
  PERFORM pg_temp.eq('super: an ended member is not signed in this week (UA, UAB, US, UF)', s #> '{people,signedInWeek}', '4');
END
$work$;

-- =====================================================================================================================
-- 3. A case with nothing: every figure 0, no last start, no work. And the function is STABLE (reads only).
-- =====================================================================================================================
DO $empty$
BEGIN
  PERFORM pg_temp.eq('an empty case', pg_temp.cov(jsonb_build_object('nCaseid', gen_random_uuid(), 'bSuper', true,
                                                                     'cDay', '2026-12-16', 'cTz', 'Asia/Kolkata')),
    '{"documents":  {"total": 0, "pdf": 0, "other": 0, "bytes": 0, "addedToday": 0, "failed": 0},
      "pagination": {"pdf": 0, "paginated": 0, "notPaginated": 0, "noTab": 0},
      "realtime":   {"sessions": 0, "published": 0, "drafts": 0, "live": 0, "lastStart": null},
      "people":     {"signedInWeek": 0},
      "work":       []}'::jsonb);
  PERFORM pg_temp.ok('the function is STABLE',
    (SELECT provolatile = 's' FROM pg_proc WHERE oid = 'public.et_case_overview_summary(json, refcursor)'::regprocedure));
END
$empty$;

ROLLBACK;
