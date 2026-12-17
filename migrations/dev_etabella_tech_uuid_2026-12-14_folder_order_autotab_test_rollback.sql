-- Test of dev_etabella_tech_uuid_2026-12-14_folder_order_autotab_rollback.sql. THROWAWAY DATABASE ONLY (etabella_rg):
--   psql -v ON_ERROR_STOP=1 -v after=<path>/..._folder_order_autotab.sql -v rollback=<path>/..._folder_order_autotab_rollback.sql -f <this file>
-- 1. migration, rollback: every new function gone, the empty new tables gone, the old tables untouched;
-- 2. migration again, a row in "FolderOrder", rollback: functions gone, "FolderOrder" and its row KEPT;
-- 3. the migration runs twice in a row without error (re-runnable).
\set ON_ERROR_STOP on
SET client_min_messages = warning;

CREATE TABLE "UserMaster"    ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"  ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE "BundleMaster"  ("nBundleid" uuid PRIMARY KEY, "nSectionid" uuid, "nParentBundleid" uuid,
  "cBundlename" varchar(250), "cBundletag" varchar(50), "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "BundleDetail"  ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid, "cTab" varchar(50),
  "cFilename" varchar(500), "cStatus" text, "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "Batchlog" ("nBlogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "cFilename" text, "cColumn" text,
  "dCreateDt" timestamp DEFAULT now(), "cStatus" varchar DEFAULT 'P', "dUpdateDt" timestamp, "cBundleids" uuid[],
  "nCaseid" uuid, "nSectionid" uuid, "nCreateId" uuid, "nUpdateid" uuid);
CREATE TABLE "BatchlogDetail" ("nBLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), column_name text, old_value text,
  new_value text, change_time timestamp DEFAULT CURRENT_TIMESTAMP, "isChange" boolean DEFAULT false, "nBlogid" uuid,
  "nBundledetailid" uuid);
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "cTab", "cFilename", "cStatus")
VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000a1', 'T1', 'keep.pdf', 'C');

CREATE FUNCTION t_new_functions() RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND (p.proname LIKE 'et\_smart\_%' OR p.proname LIKE 'et\_autotab\_%'
      OR p.proname LIKE 'et\_admin\_autotab\_%' OR p.proname LIKE 'et\_admin\_folder\_order\_%'
      OR p.proname IN ('et_sibling_smart_order', 'et_admin_section_refusal', 'et_folder_order_request',
                       'et_folder_effective_order', 'et_folder_order_json')) $$;
CREATE FUNCTION t_new_tables() RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(c.relname, ',' ORDER BY c.relname), '-') FROM pg_class c
   WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' AND c.relname IN ('FolderOrder', 'FolderOrderLog', 'AutotabRun') $$;
CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF;
END $$;

-- 3. re-runnable
\i :after
\i :after
SELECT t_same(t_new_functions()::text, '19', 'the migration creates 19 functions');
SELECT t_same(t_new_tables(), 'AutotabRun,FolderOrder,FolderOrderLog', 'and 3 tables');

-- 1. rollback on empty tables
\i :rollback
SELECT t_same(t_new_functions()::text, '0', 'rollback removes every new function');
SELECT t_same(t_new_tables(), '-', 'and the empty new tables');
SELECT t_same((SELECT "cTab" FROM "BundleDetail"), 'T1', 'old data untouched');

-- 2. a table with a row is kept, with its row
\i :after
INSERT INTO "FolderOrder" ("nSectionid", "nParentBundleid", "jOrder", "bActive", "nUpdateid")
VALUES ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-000000000000', '[]', true, NULL);
\i :rollback
SELECT t_same(t_new_functions()::text, '0', 'functions removed');
SELECT t_same(t_new_tables(), 'FolderOrder', 'the table with a row is kept, the empty ones removed');
SELECT t_same((SELECT count(*)::text FROM "FolderOrder"), '1', 'its row is kept');

\echo ALL CHECKS PASSED
