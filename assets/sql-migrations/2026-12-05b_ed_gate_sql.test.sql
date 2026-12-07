-- 2026-12-05b_ed_gate_sql.test.sql
--
-- Scratch-database test of the access-gate SQL the Export / Download (ED) check reads (roles per case, Phase 2,
-- P2-1): the download, downloadapi and export gates return, beside "bAllowed", the explicit admin flag "bAdmin" and
-- the case(s) they resolve ("aCases" / "nCaseid"). No migration goes with it: the statements live in the apps.
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database (etabella_tech_uuid included), and a database that already has
--     a "UserMaster" table.
--   * It creates the few tables the statements read (only the columns they touch, plus keys), three users (a member
--     of cases A and C, a global admin on no team, a member of case B, and for S23-S47 inactive memberships / accounts), and runs S01-S47. Each check prints
--     "Snn ok" or stops with an ERROR naming what it got.
--   * The statement texts below are copied verbatim from the apps; tools/ci/guards/ed-gate-sql.spec.ts fails when
--     they drift, so regenerate this file after changing a gate's SQL.
-- Needs psql and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -v ON_ERROR_STOP=1 -f 2026-12-05b_ed_gate_sql.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'ED gate SQL test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'ED gate SQL test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

CREATE SCHEMA IF NOT EXISTS download;
CREATE TABLE public."UserMaster" ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean DEFAULT false, "cStatus" text DEFAULT 'A');
CREATE TABLE public."CaseMaster" ("nCaseid" uuid PRIMARY KEY, "ZnCaseid" integer);
CREATE TABLE public."TeamRelation" ("nTRid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nCaseid" uuid, "nUserid" uuid, "cStatus" character(1) DEFAULT 'A');
CREATE TABLE public."SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE public."BundleMaster" ("nBundleid" uuid PRIMARY KEY, "nSectionid" uuid);
CREATE TABLE public."BundleDetail" ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid, "cPath" text);
CREATE TABLE download."ProcessMaster" ("nDPid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE public."ExportMaster" ("nExportid" uuid PRIMARY KEY, "nCaseid" uuid, "nUserid" uuid, "cExppath" text);
CREATE TABLE public."ExportDetail" ("nEDid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nExportid" uuid, "cPath" text);
CREATE TABLE public."OutputDataExport" ("nExportid" uuid PRIMARY KEY, "nCaseid" uuid, "nCreateId" uuid);

-- Users: 11111111-1111-4111-8111-111111111111 member of A (two TeamRelation rows) and C; 22222222-2222-4222-8222-222222222222 global admin on no team; 33333333-3333-4333-8333-333333333333 member of B.
INSERT INTO public."UserMaster" VALUES ('11111111-1111-4111-8111-111111111111', false), ('22222222-2222-4222-8222-222222222222', true), ('33333333-3333-4333-8333-333333333333', false),
  ('44444444-4444-4444-8444-444444444444', false);
INSERT INTO public."CaseMaster" VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1131), ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 1085), ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 1200);
INSERT INTO public."TeamRelation" ("nCaseid", "nUserid") VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111'), ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111'), ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', '11111111-1111-4111-8111-111111111111'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '33333333-3333-4333-8333-333333333333');
-- Task 30 R1: 44444444-4444-4444-8444-444444444444 has only an INACTIVE row in A (made inactive): no membership.
-- S2b (inactive): 44444444-... has an inactive TeamRelation row of A (its active account is inserted above); 55555555-...
-- is an active row of A on an inactive account; 66666666-... is a global admin whose account is inactive; 77777777-... has
-- a TeamRelation row of A with no status.
INSERT INTO public."UserMaster" VALUES ('55555555-5555-4555-8555-555555555555', false, 'I'),
  ('66666666-6666-4666-8666-666666666666', true, 'I'), ('77777777-7777-4777-8777-777777777777', false, 'A');
INSERT INTO public."TeamRelation" ("nCaseid", "nUserid", "cStatus") VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '44444444-4444-4444-8444-444444444444', 'I'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '55555555-5555-4555-8555-555555555555', 'A'), ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '77777777-7777-4777-8777-777777777777', NULL);
INSERT INTO public."SectionMaster" VALUES ('a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
-- A document of case A whose file sits under the folder of a case that does not exist (dev: case 1131 -> case1154).
INSERT INTO public."BundleDetail" VALUES ('d0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0', 'a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5', NULL, 'doc/case1154/dc_77.pdf');
INSERT INTO download."ProcessMaster" VALUES ('c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
INSERT INTO public."ExportMaster" VALUES ('e1e1e1e1-e1e1-4e1e-8e1e-e1e1e1e1e1e1', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'export/ex1234/final.pdf'),
  ('e3e3e3e3-e3e3-4e3e-8e3e-e3e3e3e3e3e3', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'export/ex55/shared.pdf'),
  ('ec1ec1ec-ec1e-4c1e-8c1e-c1ec1ec1ec1e', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', '11111111-1111-4111-8111-111111111111', 'export/ex55/shared.pdf');
INSERT INTO public."ExportDetail" ("nExportid", "cPath") VALUES ('e1e1e1e1-e1e1-4e1e-8e1e-e1e1e1e1e1e1', 'export/ed987/modified.pdf');
INSERT INTO public."OutputDataExport" VALUES ('da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111');
-- G2 (S27-S47): exports and case-data exports created by the inactive-row user (A), the inactive-account user (A) and the
-- inactive global admin (B, a case they are not on), so the creator-bound re-run rules can be tried for each.
INSERT INTO public."ExportMaster" VALUES ('e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '44444444-4444-4444-8444-444444444444', 'export/ex4444/inactive-row.pdf'), ('e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '55555555-5555-4555-8555-555555555555', 'export/ex5555/inactive-account.pdf'),
  ('e6e6e6e6-e6e6-4e6e-8e6e-e6e6e6e6e6e6', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '66666666-6666-4666-8666-666666666666', 'export/ex6666/inactive-admin.pdf');
INSERT INTO public."OutputDataExport" VALUES ('d4d4d4d4-d4d4-4d4d-8d4d-d4d4d4d4d4d4', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '44444444-4444-4444-8444-444444444444'), ('d5d5d5d5-d5d5-4d5d-8d5d-d5d5d5d5d5d5', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '55555555-5555-4555-8555-555555555555'), ('d6d6d6d6-d6d6-4d6d-8d6d-d6d6d6d6d6d6', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '66666666-6666-4666-8666-666666666666');

-- The statements, verbatim from the apps.
CREATE TEMP TABLE ed_gate_sql (name text PRIMARY KEY, sql text NOT NULL);

-- apps/download/src/auth/download-access.ts
INSERT INTO ed_gate_sql VALUES ('KEY_CASE_ACCESS_SQL', $sql$
WITH m AS (
    SELECT DISTINCT c."nCaseid"::text AS "nCaseid"
    FROM "CaseMaster" c
    JOIN "TeamRelation" tr ON tr."nCaseid" = c."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'
    JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A'
    WHERE c."nCaseid" = $2::uuid OR c."ZnCaseid" = $3::int
), a AS (
    SELECT EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."isAdmin" = true AND u."cStatus" = 'A' AND u."nUserid" = $1::uuid) AS b
)
SELECT ((SELECT a.b FROM a) OR EXISTS (SELECT 1 FROM m)) AS "bAllowed",
       (SELECT a.b FROM a) AS "bAdmin",
       ARRAY(SELECT m."nCaseid" FROM m) AS "aCases"
$sql$);

-- apps/download/src/auth/download-access.ts
INSERT INTO ed_gate_sql VALUES ('KEY_DOCUMENT_ACCESS_SQL', $sql$
SELECT cardinality(x."aCases") > 0 AS "bAllowed", x."aCases"
FROM (
    SELECT ARRAY(
        SELECT DISTINCT s."nCaseid"::text
        FROM "BundleDetail" bd
        JOIN "SectionMaster" s ON s."nSectionid" = bd."nSectionid"
        JOIN "TeamRelation" tr ON tr."nCaseid" = s."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'
        JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A'
        WHERE bd."cPath" = $2
    ) AS "aCases"
) x
$sql$);

-- apps/downloadapi/src/auth/job-access.ts
INSERT INTO ed_gate_sql VALUES ('JOB_ACCESS_SQL', $sql$
SELECT (
    EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
    OR EXISTS (
        SELECT 1
        FROM download."ProcessMaster" p
        JOIN "TeamRelation" tr ON tr."nCaseid" = p."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'
        JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A'
        WHERE p."nDPid" = $2::uuid
    )
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
(SELECT p."nCaseid"::text FROM download."ProcessMaster" p WHERE p."nDPid" = $2::uuid) AS "nCaseid"
$sql$);

-- apps/export/src/auth/export-access.ts
INSERT INTO ed_gate_sql VALUES ('EXPORT_KEY_ACCESS_SQL', $sql$
WITH x AS (
    SELECT em."nCaseid" FROM "ExportMaster" em WHERE em."cExppath" = $2
    UNION ALL
    SELECT em."nCaseid"
    FROM "ExportDetail" ed
    JOIN "ExportMaster" em ON em."nExportid" = ed."nExportid"
    WHERE ed."cPath" = $2
)
SELECT EXISTS (
    SELECT 1
    FROM x
    WHERE EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
       OR EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = x."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
ARRAY(
    SELECT DISTINCT x."nCaseid"::text
    FROM x
    WHERE EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = x."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
) AS "aCases"
$sql$);

-- apps/export/src/auth/export-access.ts
INSERT INTO ed_gate_sql VALUES ('EXPORT_RERUN_ACCESS_SQL', $sql$
SELECT EXISTS (
    SELECT 1
    FROM "ExportMaster" em
    WHERE em."nExportid" = $2::uuid
      AND em."nUserid" = $1::uuid
      AND (
        EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
        OR EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = em."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
      )
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
(SELECT em."nCaseid"::text FROM "ExportMaster" em WHERE em."nExportid" = $2::uuid) AS "nCaseid"
$sql$);

-- apps/export/src/auth/export-access.ts
INSERT INTO ed_gate_sql VALUES ('DATA_EXPORT_RERUN_ACCESS_SQL', $sql$
SELECT EXISTS (
    SELECT 1
    FROM "OutputDataExport" o
    WHERE o."nExportid" = $2::uuid
      AND o."nCreateId" = $1::uuid
      AND (
        EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
        OR EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = o."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
      )
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
(SELECT o."nCaseid"::text FROM "OutputDataExport" o WHERE o."nExportid" = $2::uuid) AS "nCaseid"
$sql$);

-- apps/export/src/auth/export-access.ts
INSERT INTO ed_gate_sql VALUES ('DATA_EXPORT_READ_ACCESS_SQL', $sql$
SELECT EXISTS (
    SELECT 1
    FROM "OutputDataExport" o
    WHERE o."nExportid" = $2::uuid
      AND (
        EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
        OR EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = o."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
      )
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
(SELECT o."nCaseid"::text FROM "OutputDataExport" o WHERE o."nExportid" = $2::uuid) AS "nCaseid"
$sql$);

-- SI1 KEY_CASE_ACCESS_SQL: inactive member (Task 30)
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'SI1 KEY_CASE_ACCESS_SQL (inactive member (Task 30)): got %', got; END IF;
  RAISE NOTICE 'SI1 ok';
END $t$;

-- SI2 JOB_ACCESS_SQL: inactive member (Task 30)
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'JOB_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'SI2 JOB_ACCESS_SQL (inactive member (Task 30)): got %', got; END IF;
  RAISE NOTICE 'SI2 ok';
END $t$;

-- SI3 EXPORT_KEY_ACCESS_SQL: inactive member (Task 30)
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'export/ex1234/final.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'SI3 EXPORT_KEY_ACCESS_SQL (inactive member (Task 30)): got %', got; END IF;
  RAISE NOTICE 'SI3 ok';
END $t$;

-- SI4 DATA_EXPORT_READ_ACCESS_SQL: inactive member (Task 30)
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_READ_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'SI4 DATA_EXPORT_READ_ACCESS_SQL (inactive member (Task 30)): got %', got; END IF;
  RAISE NOTICE 'SI4 ok';
END $t$;

-- S01 KEY_CASE_ACCESS_SQL: member, uuid key
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'S01 KEY_CASE_ACCESS_SQL (member, uuid key): got %', got; END IF;
  RAISE NOTICE 'S01 ok';
END $t$;

-- S02 KEY_CASE_ACCESS_SQL: member, legacy integer key
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, NULL::text, 1131::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'S02 KEY_CASE_ACCESS_SQL (member, legacy integer key): got %', got; END IF;
  RAISE NOTICE 'S02 ok';
END $t$;

-- S03 KEY_CASE_ACCESS_SQL: non-member
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '33333333-3333-4333-8333-333333333333'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S03 KEY_CASE_ACCESS_SQL (non-member): got %', got; END IF;
  RAISE NOTICE 'S03 ok';
END $t$;

-- S04 KEY_CASE_ACCESS_SQL: global admin on no team
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '22222222-2222-4222-8222-222222222222'::text, NULL::text, 1085::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":true,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S04 KEY_CASE_ACCESS_SQL (global admin on no team): got %', got; END IF;
  RAISE NOTICE 'S04 ok';
END $t$;

-- S05 KEY_CASE_ACCESS_SQL: case that does not exist
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, NULL::text, 1154::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S05 KEY_CASE_ACCESS_SQL (case that does not exist): got %', got; END IF;
  RAISE NOTICE 'S05 ok';
END $t$;

-- S06 KEY_DOCUMENT_ACCESS_SQL: member through a document under another folder
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_DOCUMENT_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'doc/case1154/dc_77.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'S06 KEY_DOCUMENT_ACCESS_SQL (member through a document under another folder): got %', got; END IF;
  RAISE NOTICE 'S06 ok';
END $t$;

-- S07 KEY_DOCUMENT_ACCESS_SQL: non-member through a document
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_DOCUMENT_ACCESS_SQL') || ') r' INTO got USING '33333333-3333-4333-8333-333333333333'::text, 'doc/case1154/dc_77.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S07 KEY_DOCUMENT_ACCESS_SQL (non-member through a document): got %', got; END IF;
  RAISE NOTICE 'S07 ok';
END $t$;

-- S08 JOB_ACCESS_SQL: member, job of their case
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'JOB_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S08 JOB_ACCESS_SQL (member, job of their case): got %', got; END IF;
  RAISE NOTICE 'S08 ok';
END $t$;

-- S09 JOB_ACCESS_SQL: non-member
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'JOB_ACCESS_SQL') || ') r' INTO got USING '33333333-3333-4333-8333-333333333333'::text, 'c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S09 JOB_ACCESS_SQL (non-member): got %', got; END IF;
  RAISE NOTICE 'S09 ok';
END $t$;

-- S10 JOB_ACCESS_SQL: admin, unknown job
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'JOB_ACCESS_SQL') || ') r' INTO got USING '22222222-2222-4222-8222-222222222222'::text, 'deadbeef-dead-4bee-8eef-deadbeefdead'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":true,"nCaseid":null}'::jsonb THEN RAISE EXCEPTION 'S10 JOB_ACCESS_SQL (admin, unknown job): got %', got; END IF;
  RAISE NOTICE 'S10 ok';
END $t$;

-- S11 EXPORT_KEY_ACCESS_SQL: member, merged file
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'export/ex1234/final.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'S11 EXPORT_KEY_ACCESS_SQL (member, merged file): got %', got; END IF;
  RAISE NOTICE 'S11 ok';
END $t$;

-- S12 EXPORT_KEY_ACCESS_SQL: member, per-document file
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'export/ed987/modified.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'S12 EXPORT_KEY_ACCESS_SQL (member, per-document file): got %', got; END IF;
  RAISE NOTICE 'S12 ok';
END $t$;

-- S13 EXPORT_KEY_ACCESS_SQL: non-member
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '33333333-3333-4333-8333-333333333333'::text, 'export/ed987/modified.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S13 EXPORT_KEY_ACCESS_SQL (non-member): got %', got; END IF;
  RAISE NOTICE 'S13 ok';
END $t$;

-- S14 EXPORT_KEY_ACCESS_SQL: admin
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '22222222-2222-4222-8222-222222222222'::text, 'export/ed987/modified.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":true,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S14 EXPORT_KEY_ACCESS_SQL (admin): got %', got; END IF;
  RAISE NOTICE 'S14 ok';
END $t$;

-- S15 EXPORT_KEY_ACCESS_SQL: admin, path no export recorded
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '22222222-2222-4222-8222-222222222222'::text, 'export/ed000/none.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":true,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S15 EXPORT_KEY_ACCESS_SQL (admin, path no export recorded): got %', got; END IF;
  RAISE NOTICE 'S15 ok';
END $t$;

-- S16 EXPORT_KEY_ACCESS_SQL: file recorded by exports of two member cases
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'export/ex55/shared.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","cccccccc-cccc-4ccc-8ccc-cccccccccccc"]}'::jsonb THEN RAISE EXCEPTION 'S16 EXPORT_KEY_ACCESS_SQL (file recorded by exports of two member cases): got %', got; END IF;
  RAISE NOTICE 'S16 ok';
END $t$;

-- S17 EXPORT_RERUN_ACCESS_SQL: creator and member
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'e1e1e1e1-e1e1-4e1e-8e1e-e1e1e1e1e1e1'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S17 EXPORT_RERUN_ACCESS_SQL (creator and member): got %', got; END IF;
  RAISE NOTICE 'S17 ok';
END $t$;

-- S18 EXPORT_RERUN_ACCESS_SQL: not the creator
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '33333333-3333-4333-8333-333333333333'::text, 'e1e1e1e1-e1e1-4e1e-8e1e-e1e1e1e1e1e1'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S18 EXPORT_RERUN_ACCESS_SQL (not the creator): got %', got; END IF;
  RAISE NOTICE 'S18 ok';
END $t$;

-- S19 DATA_EXPORT_RERUN_ACCESS_SQL: creator and member
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S19 DATA_EXPORT_RERUN_ACCESS_SQL (creator and member): got %', got; END IF;
  RAISE NOTICE 'S19 ok';
END $t$;

-- S20 DATA_EXPORT_READ_ACCESS_SQL: member
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_READ_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S20 DATA_EXPORT_READ_ACCESS_SQL (member): got %', got; END IF;
  RAISE NOTICE 'S20 ok';
END $t$;

-- S21 DATA_EXPORT_READ_ACCESS_SQL: non-member
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_READ_ACCESS_SQL') || ') r' INTO got USING '33333333-3333-4333-8333-333333333333'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S21 DATA_EXPORT_READ_ACCESS_SQL (non-member): got %', got; END IF;
  RAISE NOTICE 'S21 ok';
END $t$;

-- S22 DATA_EXPORT_READ_ACCESS_SQL: admin
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_READ_ACCESS_SQL') || ') r' INTO got USING '22222222-2222-4222-8222-222222222222'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":true,"bAdmin":true,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S22 DATA_EXPORT_READ_ACCESS_SQL (admin): got %', got; END IF;
  RAISE NOTICE 'S22 ok';
END $t$;

-- S23 KEY_CASE_ACCESS_SQL: inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S23 KEY_CASE_ACCESS_SQL (inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'S23 ok';
END $t$;

-- S24 KEY_CASE_ACCESS_SQL: active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S24 KEY_CASE_ACCESS_SQL (active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'S24 ok';
END $t$;

-- S25 KEY_CASE_ACCESS_SQL: global admin with an inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '66666666-6666-4666-8666-666666666666'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S25 KEY_CASE_ACCESS_SQL (global admin with an inactive account): got %', got; END IF;
  RAISE NOTICE 'S25 ok';
END $t$;

-- S26 KEY_CASE_ACCESS_SQL: TeamRelation row with no status
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_CASE_ACCESS_SQL') || ') r' INTO got USING '77777777-7777-4777-8777-777777777777'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::int;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S26 KEY_CASE_ACCESS_SQL (TeamRelation row with no status): got %', got; END IF;
  RAISE NOTICE 'S26 ok';
END $t$;

-- S27 KEY_DOCUMENT_ACCESS_SQL: inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_DOCUMENT_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'doc/case1154/dc_77.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S27 KEY_DOCUMENT_ACCESS_SQL (inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'S27 ok';
END $t$;

-- S28 KEY_DOCUMENT_ACCESS_SQL: active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_DOCUMENT_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, 'doc/case1154/dc_77.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S28 KEY_DOCUMENT_ACCESS_SQL (active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'S28 ok';
END $t$;

-- S29 KEY_DOCUMENT_ACCESS_SQL: TeamRelation row with no status
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'KEY_DOCUMENT_ACCESS_SQL') || ') r' INTO got USING '77777777-7777-4777-8777-777777777777'::text, 'doc/case1154/dc_77.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S29 KEY_DOCUMENT_ACCESS_SQL (TeamRelation row with no status): got %', got; END IF;
  RAISE NOTICE 'S29 ok';
END $t$;

-- S30 JOB_ACCESS_SQL: inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'JOB_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S30 JOB_ACCESS_SQL (inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'S30 ok';
END $t$;

-- S31 JOB_ACCESS_SQL: active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'JOB_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, 'c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S31 JOB_ACCESS_SQL (active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'S31 ok';
END $t$;

-- S32 JOB_ACCESS_SQL: global admin with an inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'JOB_ACCESS_SQL') || ') r' INTO got USING '66666666-6666-4666-8666-666666666666'::text, 'c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S32 JOB_ACCESS_SQL (global admin with an inactive account): got %', got; END IF;
  RAISE NOTICE 'S32 ok';
END $t$;

-- S33 EXPORT_KEY_ACCESS_SQL: inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'export/ex1234/final.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S33 EXPORT_KEY_ACCESS_SQL (inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'S33 ok';
END $t$;

-- S34 EXPORT_KEY_ACCESS_SQL: active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, 'export/ed987/modified.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S34 EXPORT_KEY_ACCESS_SQL (active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'S34 ok';
END $t$;

-- S35 EXPORT_KEY_ACCESS_SQL: global admin with an inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '66666666-6666-4666-8666-666666666666'::text, 'export/ex1234/final.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S35 EXPORT_KEY_ACCESS_SQL (global admin with an inactive account): got %', got; END IF;
  RAISE NOTICE 'S35 ok';
END $t$;

-- S36 EXPORT_KEY_ACCESS_SQL: own export, inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_KEY_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'export/ex4444/inactive-row.pdf'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'S36 EXPORT_KEY_ACCESS_SQL (own export, inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'S36 ok';
END $t$;

-- S37 EXPORT_RERUN_ACCESS_SQL: creator, inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S37 EXPORT_RERUN_ACCESS_SQL (creator, inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'S37 ok';
END $t$;

-- S38 EXPORT_RERUN_ACCESS_SQL: creator, active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, 'e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S38 EXPORT_RERUN_ACCESS_SQL (creator, active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'S38 ok';
END $t$;

-- S39 EXPORT_RERUN_ACCESS_SQL: creator, global admin with an inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '66666666-6666-4666-8666-666666666666'::text, 'e6e6e6e6-e6e6-4e6e-8e6e-e6e6e6e6e6e6'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}'::jsonb THEN RAISE EXCEPTION 'S39 EXPORT_RERUN_ACCESS_SQL (creator, global admin with an inactive account): got %', got; END IF;
  RAISE NOTICE 'S39 ok';
END $t$;

-- S40 DATA_EXPORT_RERUN_ACCESS_SQL: creator, inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'd4d4d4d4-d4d4-4d4d-8d4d-d4d4d4d4d4d4'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S40 DATA_EXPORT_RERUN_ACCESS_SQL (creator, inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'S40 ok';
END $t$;

-- S41 DATA_EXPORT_RERUN_ACCESS_SQL: creator, active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, 'd5d5d5d5-d5d5-4d5d-8d5d-d5d5d5d5d5d5'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S41 DATA_EXPORT_RERUN_ACCESS_SQL (creator, active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'S41 ok';
END $t$;

-- S42 DATA_EXPORT_RERUN_ACCESS_SQL: creator, global admin with an inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_RERUN_ACCESS_SQL') || ') r' INTO got USING '66666666-6666-4666-8666-666666666666'::text, 'd6d6d6d6-d6d6-4d6d-8d6d-d6d6d6d6d6d6'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}'::jsonb THEN RAISE EXCEPTION 'S42 DATA_EXPORT_RERUN_ACCESS_SQL (creator, global admin with an inactive account): got %', got; END IF;
  RAISE NOTICE 'S42 ok';
END $t$;

-- S43 DATA_EXPORT_READ_ACCESS_SQL: inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_READ_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S43 DATA_EXPORT_READ_ACCESS_SQL (inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'S43 ok';
END $t$;

-- S44 DATA_EXPORT_READ_ACCESS_SQL: active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_READ_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S44 DATA_EXPORT_READ_ACCESS_SQL (active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'S44 ok';
END $t$;

-- S45 DATA_EXPORT_READ_ACCESS_SQL: global admin with an inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_READ_ACCESS_SQL') || ') r' INTO got USING '66666666-6666-4666-8666-666666666666'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S45 DATA_EXPORT_READ_ACCESS_SQL (global admin with an inactive account): got %', got; END IF;
  RAISE NOTICE 'S45 ok';
END $t$;

-- S46 DATA_EXPORT_READ_ACCESS_SQL: TeamRelation row with no status
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'DATA_EXPORT_READ_ACCESS_SQL') || ') r' INTO got USING '77777777-7777-4777-8777-777777777777'::text, 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S46 DATA_EXPORT_READ_ACCESS_SQL (TeamRelation row with no status): got %', got; END IF;
  RAISE NOTICE 'S46 ok';
END $t$;

-- S47 JOB_ACCESS_SQL: TeamRelation row with no status
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM ed_gate_sql WHERE name = 'JOB_ACCESS_SQL') || ') r' INTO got USING '77777777-7777-4777-8777-777777777777'::text, 'c0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bAllowed":false,"bAdmin":false,"nCaseid":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}'::jsonb THEN RAISE EXCEPTION 'S47 JOB_ACCESS_SQL (TeamRelation row with no status): got %', got; END IF;
  RAISE NOTICE 'S47 ok';
END $t$;

\echo 'ED gate SQL test: S01-S47 passed'
