-- Fixture of the two-session test of dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql.
-- THROWAWAY DATABASE ONLY: run by ..._test_concurrency.sh, which creates etabella_rg on a local server.
--
-- case ca: section s1   b0 "Root" (K)        a.pdf (no tab: becomes K), b.pdf (K1: already right, not changed)
--                         b1 "Sub"            c.pdf (becomes K2; b1 gets K2)
--                         b2 "Empty" (E)      no file: not changed
--          section s2   g0 "Other" (G)       x.pdf
\set ON_ERROR_STOP on
CREATE FUNCTION u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-0000-0000-' || lpad(t, 12, '0'))::uuid $$;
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

INSERT INTO "UserMaster" VALUES (u('2'), false);
INSERT INTO "TeamRelation" VALUES (u('ca'), u('2'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A');
INSERT INTO "SectionMaster" VALUES (u('51'), u('ca')), (u('52'), u('ca'));
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES
  (u('b0'), u('51'), NULL, 'Root', 'K'), (u('b1'), u('51'), u('b0'), 'Sub', NULL), (u('b2'), u('51'), u('b0'), 'Empty', 'E'),
  (u('90'), u('52'), NULL, 'Other', 'G');
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cTab", "cFilename", "cStatus") VALUES
  (u('fa'), u('51'), u('b0'), NULL, 'a.pdf', 'C'), (u('fb'), u('51'), u('b0'), 'K1', 'b.pdf', 'C'),
  (u('fc'), u('51'), u('b1'), NULL, 'c.pdf', 'C'), (u('f9'), u('52'), u('90'), NULL, 'x.pdf', 'C');

\i :after

-- preview, then apply what was previewed, as the Case Admin; the apply's answer
CREATE FUNCTION t_apply(sec uuid, folder uuid) RETURNS text LANGUAGE plpgsql AS $$
DECLARE c refcursor; r record; p jsonb; a jsonb;
  req jsonb := jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nSectionid', sec, 'nBundleid', folder);
BEGIN
  c := et_admin_autotab_preview(req::json, 'tp'); FETCH c INTO r; CLOSE c; p := to_jsonb(r);
  c := et_admin_autotab_apply((req || jsonb_build_object('cFingerprint', p ->> 'cFingerprint'))::json, 'ta'); FETCH c INTO r; CLOSE c;
  a := to_jsonb(r);
  RETURN a ->> 'value';
END $$;
