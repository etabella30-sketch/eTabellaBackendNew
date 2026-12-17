-- Test of dev_etabella_tech_uuid_2026-12-16_folder_hides_doc_open.sql (finding S2 Phase 2 part 2: opening one document by
-- id ignored folder hides and private sections; the open-document gate et_can_access_filedata did not exist). Runs ONLY
-- in a new database whose name starts with etabella_scratch_s2_o and whose tables are empty: a schema-only copy of the
-- isolated stack's database with the Phase 1 helpers in place, for example
--   createdb etabella_scratch_s2_o1 && pg_restore -s -d etabella_scratch_s2_o1 <a directory dump of etabella>
--   psql -d etabella_scratch_s2_o1 -f dev_etabella_tech_uuid_2026-12-16_search_folder_hides.sql         (Phase 1 helpers)
--   psql -d etabella_scratch_s2_o1 -v before=<the doc-open rollback> -v migration=<the doc-open migration> -f <this file>
--                                                                                (GREEN: every check PASS)
--   ... the same without -v migration                                           (RED: production's state, checks FAIL)
-- -v before puts production's state in place (the rollback script: production's et_individual_doc_info, no gate, no
-- et_doc_visible). It loads a small fixture (fixed ids starting 5e2), records every call, applies the migration when
-- -v migration is given, records the same calls again and checks them. Each check prints PASS or FAIL; the run ends with
-- an error when any check failed. Nothing outside the fixture is read or written.
--
-- Fixture (case K; MB = Master Bundle, shared; CBA / CBB / CBC = A's / B's / C's private core bundle):
--   MB  TOP > SUB > LATER (TOP hidden from A, G and super admin S; SUB from A; LATER made after the hide, no row)
--       VIS > VISSUB; LX <-> LY (a loop; A hides LX)
--       documents: top (TOP, tab Z1), sub (SUB, Z1.1), later (LATER), vis (VIS, Z2), fh (VIS; file-hidden from A and S),
--                  loop (LY), root (no folder, Z0), dup (VIS, tab Z1.1 like sub)
--   CBB  CB1 > CB1S; documents priv (CB1, tab P1), pa (CB1, assigned into VIS), ph (CB1, assigned into TOP);
--        B assigned "top" into CB1. D and G have a section share of CBB; F a folder share of CB1.
--   CBA  CA1: A assigned "sub" and "vis" into it.
--   Quick View shares (LocationShare): B shared priv with C, and top with A.
--   Case K2: one loose document "other" (tab O1) in its Master Bundle MB2; nobody but S may open it.
--   Users: A (hides), B (owns CBB), C (no hides), D, F, G (shares), S (super admin with hides; no team row),
--          E (team row ended yesterday), I (team row inactive), N (no team row), X (team row, no UserMaster row).
\set ON_ERROR_STOP 1
SET client_min_messages = warning;
SET statement_timeout = '20s';

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s2\_o%' THEN
    RAISE EXCEPTION 'This test runs only in a new database whose name starts with etabella_scratch_s2_o, not "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM "BundleMaster") OR EXISTS (SELECT 1 FROM "BundleDetail") OR EXISTS (SELECT 1 FROM "UserMaster") THEN
    RAISE EXCEPTION '% is not empty: use a new schema-only copy.', current_database();
  END IF;
  IF to_regprocedure('public.et_hidden_folder_ids(uuid)') IS NULL OR to_regprocedure('public.et_section_visible(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply the Phase 1 migration (search_folder_hides) to this scratch database first.';
  END IF;
END $guard$;

\if :{?before}
\echo == installing the production state from :before
\i :before
\else
\echo == -v before is required (the doc-open rollback script = the production state)
DO $$ BEGIN RAISE EXCEPTION 'missing -v before'; END $$;
\endif

SELECT md5(replace(pg_get_functiondef('public.et_individual_doc_info(json,refcursor)'::regprocedure), chr(13), '')) AS docinfo_md5,
       to_regprocedure('public.et_can_access_filedata(json,refcursor)') IS NOT NULL AS gate_exists,
       to_regprocedure('public.et_doc_visible(uuid,uuid)') IS NOT NULL AS doc_visible_exists;

-- ===== fixture (sym triggers off: this is a throwaway copy) =====
SET session_replication_role = replica;
INSERT INTO "UserMaster" ("nUserid", "isAdmin") VALUES
  ('5e200000-0000-4000-8000-00000000000a', false), ('5e200000-0000-4000-8000-00000000000b', false),
  ('5e200000-0000-4000-8000-00000000000c', false), ('5e200000-0000-4000-8000-00000000000d', false),
  ('5e200000-0000-4000-8000-00000000000f', false), ('5e200000-0000-4000-8000-000000000006', false),
  ('5e200000-0000-4000-8000-000000000005', true),  ('5e200000-0000-4000-8000-00000000000e', false),
  ('5e200000-0000-4000-8000-000000000001', false), ('5e200000-0000-4000-8000-000000000009', false);
INSERT INTO "TeamRelation" ("nTRid", "nCaseid", "nUserid", "cStatus", "dAccessEnd") VALUES
  ('5e270000-0000-4000-8000-00000000000a', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000a', 'A', NULL),
  ('5e270000-0000-4000-8000-00000000000b', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000b', 'A', NULL),
  ('5e270000-0000-4000-8000-00000000000c', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000c', 'A', NULL),
  ('5e270000-0000-4000-8000-00000000000d', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000d', 'A', NULL),
  ('5e270000-0000-4000-8000-00000000000f', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000f', 'A', NULL),
  ('5e270000-0000-4000-8000-000000000006', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-000000000006', 'A', NULL),
  ('5e270000-0000-4000-8000-00000000000e', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000e', 'A', now() - interval '1 day'),
  ('5e270000-0000-4000-8000-000000000001', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-000000000001', 'I', NULL),
  ('5e270000-0000-4000-8000-000000000002', '5e2c0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-000000000002', 'A', NULL);
INSERT INTO "SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype", "nUserid") VALUES
  ('5e250000-0000-4000-8000-000000000001', '5e2c0000-0000-4000-8000-000000000001', 'Master Bundle', 'MB', NULL),
  ('5e250000-0000-4000-8000-00000000000a', '5e2c0000-0000-4000-8000-000000000001', 'My bundle', 'CB', '5e200000-0000-4000-8000-00000000000a'),
  ('5e250000-0000-4000-8000-00000000000b', '5e2c0000-0000-4000-8000-000000000001', 'My bundle', 'CB', '5e200000-0000-4000-8000-00000000000b'),
  ('5e250000-0000-4000-8000-000000000002', '5e2c0000-0000-4000-8000-000000000002', 'Master Bundle', 'MB', NULL);
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundletag", "cBundlename") VALUES
  ('5e2b0000-0000-4000-8000-000000000001', '5e250000-0000-4000-8000-000000000001', NULL, 'A', 'Zebra Top folder'),
  ('5e2b0000-0000-4000-8000-000000000002', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000001', 'A.1', 'Zebra Sub folder'),
  ('5e2b0000-0000-4000-8000-000000000003', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000002', 'A.1.1', 'Zebra Later folder'),
  ('5e2b0000-0000-4000-8000-000000000004', '5e250000-0000-4000-8000-000000000001', NULL, 'B', 'Zebra Visible'),
  ('5e2b0000-0000-4000-8000-000000000005', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'B.1', 'Zebra Visible sub'),
  ('5e2b0000-0000-4000-8000-000000000006', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000007', 'L', 'Zebra Loop X'),
  ('5e2b0000-0000-4000-8000-000000000007', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000006', 'L.1', 'Zebra Loop Y'),
  ('5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', NULL, 'CA', 'A core'),
  ('5e2b0000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', NULL, 'P', 'B private'),
  ('5e2b0000-0000-4000-8000-00000000000c', '5e250000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-00000000000b', 'P.1', 'Zebra private sub');
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cFilename", "cTab", "cExhibitno", "dIntrestDt", "cStatus", "cFiletype", "cPage") VALUES
  ('5e2d0000-0000-4000-8000-000000000001', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000001', 'Zebra top.pdf', 'Z1', 'Z-001', NULL, 'C', 'pdf', '1-2'),
  ('5e2d0000-0000-4000-8000-000000000002', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000002', 'Zebra sub.pdf', 'Z1.1', NULL, NULL, 'C', 'pdf', '3-4'),
  ('5e2d0000-0000-4000-8000-000000000003', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000003', 'Zebra later.pdf', 'Z1.1.1', NULL, '2015-05-05', 'C', 'pdf', '5-6'),
  ('5e2d0000-0000-4000-8000-000000000004', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'Zebra visible.pdf', 'Z2', 'Z-002', NULL, 'C', 'pdf', '7-8'),
  ('5e2d0000-0000-4000-8000-000000000005', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'Zebra filehide.pdf', 'Z3', NULL, NULL, 'C', 'pdf', '9'),
  ('5e2d0000-0000-4000-8000-000000000006', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000007', 'Zebra loop.pdf', 'Z4', NULL, NULL, 'C', 'pdf', '10'),
  ('5e2d0000-0000-4000-8000-000000000007', '5e250000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-00000000000b', 'Zebra private.pdf', 'P1', NULL, NULL, 'C', 'pdf', '1'),
  ('5e2d0000-0000-4000-8000-000000000008', '5e250000-0000-4000-8000-000000000001', NULL, 'Zebra rootdoc.pdf', 'Z0', NULL, NULL, 'C', 'pdf', '11'),
  ('5e2d0000-0000-4000-8000-000000000009', '5e250000-0000-4000-8000-000000000002', NULL, 'Other case.pdf', 'O1', NULL, NULL, 'C', 'pdf', '1'),
  ('5e2d0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-000000000004', 'Zebra duplicate tab.pdf', 'Z1.1', NULL, NULL, 'C', 'pdf', '12'),
  ('5e2d0000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-00000000000b', 'Zebra private assigned.pdf', 'P2', NULL, NULL, 'C', 'pdf', '2'),
  ('5e2d0000-0000-4000-8000-00000000000c', '5e250000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-00000000000b', 'Zebra private into hidden.pdf', 'P3', NULL, NULL, 'C', 'pdf', '3');
INSERT INTO "BMPermission" ("nUserid", "nBundleid") VALUES
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000001'),
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000002'),
  ('5e200000-0000-4000-8000-00000000000a', '5e2b0000-0000-4000-8000-000000000006'),
  ('5e200000-0000-4000-8000-000000000006', '5e2b0000-0000-4000-8000-000000000001'),
  ('5e200000-0000-4000-8000-000000000005', '5e2b0000-0000-4000-8000-000000000001');
INSERT INTO "BDPermission" ("nUserid", "nBundledetailid") VALUES
  ('5e200000-0000-4000-8000-00000000000a', '5e2d0000-0000-4000-8000-000000000005'),
  ('5e200000-0000-4000-8000-000000000005', '5e2d0000-0000-4000-8000-000000000005');
INSERT INTO "BDAssignment" ("nBundledetailid", "nBundleid", "nSectionid", "nUserid") VALUES
  ('5e2d0000-0000-4000-8000-000000000002', '5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', '5e200000-0000-4000-8000-00000000000a'),
  ('5e2d0000-0000-4000-8000-000000000004', '5e2b0000-0000-4000-8000-00000000000a', '5e250000-0000-4000-8000-00000000000a', '5e200000-0000-4000-8000-00000000000a'),
  ('5e2d0000-0000-4000-8000-000000000001', '5e2b0000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', '5e200000-0000-4000-8000-00000000000b'),
  ('5e2d0000-0000-4000-8000-00000000000b', '5e2b0000-0000-4000-8000-000000000004', '5e250000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000b'),
  ('5e2d0000-0000-4000-8000-00000000000c', '5e2b0000-0000-4000-8000-000000000001', '5e250000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000b');
INSERT INTO "BDShare" ("nUserid", "nMasterid", "nSectionid", "nBundleid", "nBundledetailid") VALUES
  ('5e200000-0000-4000-8000-00000000000d', '5e200000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', NULL, NULL),
  ('5e200000-0000-4000-8000-000000000006', '5e200000-0000-4000-8000-00000000000b', '5e250000-0000-4000-8000-00000000000b', NULL, NULL),
  ('5e200000-0000-4000-8000-00000000000f', '5e200000-0000-4000-8000-00000000000b', NULL, '5e2b0000-0000-4000-8000-00000000000b', NULL);
INSERT INTO "LocationShare" ("nLSid", "nBundledetailid", "nUserid", "nShareby") VALUES
  ('5e2e0000-0000-4000-8000-000000000001', '5e2d0000-0000-4000-8000-000000000007', '5e200000-0000-4000-8000-00000000000c', '5e200000-0000-4000-8000-00000000000b'),
  ('5e2e0000-0000-4000-8000-000000000002', '5e2d0000-0000-4000-8000-000000000001', '5e200000-0000-4000-8000-00000000000a', '5e200000-0000-4000-8000-00000000000b');
SET session_replication_role = origin;

-- ===== call helpers =====
CREATE TEMP TABLE ids(k text PRIMARY KEY, id uuid);
INSERT INTO ids VALUES
 ('A','5e200000-0000-4000-8000-00000000000a'),('B','5e200000-0000-4000-8000-00000000000b'),('C','5e200000-0000-4000-8000-00000000000c'),
 ('D','5e200000-0000-4000-8000-00000000000d'),('F','5e200000-0000-4000-8000-00000000000f'),('G','5e200000-0000-4000-8000-000000000006'),
 ('S','5e200000-0000-4000-8000-000000000005'),('E','5e200000-0000-4000-8000-00000000000e'),('I','5e200000-0000-4000-8000-000000000001'),
 ('N','5e200000-0000-4000-8000-000000000009'),('X','5e200000-0000-4000-8000-000000000002'),
 ('K','5e2c0000-0000-4000-8000-000000000001'),('K2','5e2c0000-0000-4000-8000-000000000002'),
 ('top','5e2d0000-0000-4000-8000-000000000001'),('sub','5e2d0000-0000-4000-8000-000000000002'),('later','5e2d0000-0000-4000-8000-000000000003'),
 ('vis','5e2d0000-0000-4000-8000-000000000004'),('fh','5e2d0000-0000-4000-8000-000000000005'),('loop','5e2d0000-0000-4000-8000-000000000006'),
 ('priv','5e2d0000-0000-4000-8000-000000000007'),('root','5e2d0000-0000-4000-8000-000000000008'),('other','5e2d0000-0000-4000-8000-000000000009'),
 ('dup','5e2d0000-0000-4000-8000-00000000000a'),('pa','5e2d0000-0000-4000-8000-00000000000b'),('ph','5e2d0000-0000-4000-8000-00000000000c'),
 ('nodoc','5e2d0000-0000-4000-8000-0000000000ff');
CREATE FUNCTION pg_temp.i(k text) RETURNS uuid LANGUAGE sql STABLE AS $f$ SELECT id FROM ids WHERE ids.k = $1 $f$;

-- kind G = et_can_access_filedata by id, T = by tab (doc holds the tab, sec the case key), I = et_individual_doc_info,
-- V = et_doc_visible. The answer as text: G/T the gate's one row as JSON ('missing' when the function does not exist),
-- I 'row' / 'none' plus a fingerprint of the row, V 'true' / 'false' ('missing').
CREATE FUNCTION pg_temp.run(kind text, who text, doc text, cas text, OUT answer text, OUT fp text) LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; n int := 0; acc text := ''; p jsonb; v boolean;
BEGIN
  p := jsonb_build_object('nMasterid', pg_temp.i(who));
  IF kind IN ('G', 'T') THEN
    IF to_regprocedure('public.et_can_access_filedata(json,refcursor)') IS NULL THEN answer := 'missing'; RETURN; END IF;
    p := p || CASE WHEN kind = 'G' THEN jsonb_build_object('nBundledetailid', pg_temp.i(doc))
                   ELSE jsonb_build_object('cTab', doc) || CASE WHEN cas IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('nCaseid', pg_temp.i(cas)) END END;
    EXECUTE 'SELECT x FROM public.et_can_access_filedata($1, ''gate'') x' INTO c USING p::json;
    LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; n := n + 1; acc := to_jsonb(r)::text; END LOOP;
    CLOSE c;
    answer := CASE WHEN n = 1 THEN acc ELSE format('%s rows', n) END;
  ELSIF kind = 'I' THEN
    SELECT public.et_individual_doc_info((p || jsonb_build_object('nBundledetailid', pg_temp.i(doc)))::json, 'info') INTO c;
    LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; n := n + 1; acc := acc || to_jsonb(r)::text || E'\n'; END LOOP;
    CLOSE c;
    answer := CASE n WHEN 0 THEN 'none' WHEN 1 THEN 'row' ELSE format('%s rows', n) END;
    fp := md5(acc);
  ELSE
    IF to_regprocedure('public.et_doc_visible(uuid,uuid)') IS NULL THEN answer := 'missing'; RETURN; END IF;
    EXECUTE 'SELECT public.et_doc_visible($1, $2)' INTO v USING pg_temp.i(who), pg_temp.i(doc);
    answer := v::text;
  END IF;
END $f$;

CREATE TEMP TABLE calls(n int PRIMARY KEY, kind text, who text, doc text, cas text, want text, parity boolean, why text);
INSERT INTO calls VALUES
 -- the gate by id: {"allowed": true|false}
 ( 1,'G','A','top',  NULL,'f',false,'TOP hidden from A (a Quick View share does not lift a hide)'),
 ( 2,'G','A','sub',  NULL,'f',false,'SUB hidden from A'),
 ( 3,'G','A','later',NULL,'f',false,'below hidden SUB, no row of its own'),
 ( 4,'G','A','vis',  NULL,'t',false,'visible'),
 ( 5,'G','A','fh',   NULL,'f',false,'file hide'),
 ( 6,'G','A','loop', NULL,'f',false,'LY is below LX (hidden), loop'),
 ( 7,'G','A','priv', NULL,'f',false,'B''s private section, not shared with A'),
 ( 8,'G','A','root', NULL,'t',false,'loose document of a shared section'),
 ( 9,'G','A','other',NULL,'f',false,'another case'),
 (10,'G','A','pa',   NULL,'t',false,'B''s private document assigned into VIS'),
 (11,'G','A','ph',   NULL,'f',false,'B''s private document assigned only into TOP (hidden from A)'),
 (12,'G','A','dup',  NULL,'t',false,'visible'),
 (13,'G','B','top',  NULL,'t',false,'no hides'),
 (14,'G','B','priv', NULL,'t',false,'own private section'),
 (15,'G','B','sub',  NULL,'t',false,'no hides'),
 (16,'G','B','other',NULL,'f',false,'another case'),
 (17,'G','B','pa',   NULL,'t',false,'own private section'),
 (18,'G','C','priv', NULL,'t',false,'Quick View share from B'),
 (19,'G','C','vis',  NULL,'t',false,'no hides'),
 (20,'G','C','later',NULL,'t',false,'no hides'),
 (21,'G','C','fh',   NULL,'t',false,'the file hide is A''s'),
 (22,'G','C','pa',   NULL,'t',false,'assigned into VIS'),
 (23,'G','C','ph',   NULL,'t',false,'assigned into TOP, not hidden from C'),
 (24,'G','C','other',NULL,'f',false,'another case'),
 (25,'G','D','priv', NULL,'t',false,'section share of CBB'),
 (26,'G','D','top',  NULL,'t',false,'no hides'),
 (27,'G','F','priv', NULL,'t',false,'folder share of CB1'),
 (28,'G','G','top',  NULL,'f',false,'TOP hidden from G'),
 (29,'G','G','priv', NULL,'t',false,'section share of CBB'),
 (30,'G','G','ph',   NULL,'t',false,'its own folder CB1 is shared with G and not hidden'),
 (31,'G','S','top',  NULL,'t',false,'super admin: folder hides do not limit (D2 a)'),
 (32,'G','S','fh',   NULL,'f',false,'super admin: a file hide still applies'),
 (33,'G','S','other',NULL,'t',false,'super admin, any case'),
 (34,'G','S','priv', NULL,'t',false,'super admin'),
 (35,'G','E','vis',  NULL,'f',false,'access ended yesterday'),
 (36,'G','N','vis',  NULL,'f',false,'not on the case'),
 (37,'G','I','vis',  NULL,'f',false,'inactive team row'),
 (38,'G','X','vis',  NULL,'t',false,'active team row, no UserMaster row'),
 (39,'G','nobody','vis',NULL,'f',false,'no caller'),
 (40,'G','A','nodoc',NULL,'f',false,'no such document'),
 -- the gate by tab (as et_get_filedata: the tab within nCaseid, trimmed, case ignored)
 (41,'T','A','Z2',   'K', 't',false,'vis'),
 (42,'T','A','Z1',   'K', 'f',false,'top, hidden'),
 (43,'T','A',' z2 ', 'K', 't',false,'trimmed, case ignored'),
 (44,'T','A','Z1.1', 'K', 'f',false,'sub (hidden) and dup (visible) share the tab: every one must be open'),
 (45,'T','C','Z1.1', 'K', 't',false,'both open to C'),
 (46,'T','A','O1',   'K2','f',false,'A is not on K2'),
 (47,'T','A','O1',   'K', 'f',false,'no such tab in K'),
 (48,'T','S','O1',   'K2','t',false,'super admin'),
 (49,'T','N','Z2',   'K', 'f',false,'not on the case'),
 (50,'T','A','Z2',   NULL,'f',false,'by tab without a case'),
 (51,'T','C','P1',   'K', 't',false,'priv, Quick View share'),
 (52,'T','A','P1',   'K', 'f',false,'priv, B''s private section'),
 -- et_individual_doc_info: same columns and row as before, or no row
 (61,'I','A','top',  NULL,'none',false,'hidden folder (leaked before)'),
 (62,'I','A','vis',  NULL,'row', true, 'visible'),
 (63,'I','A','fh',   NULL,'none',true, 'file hide (as before)'),
 (64,'I','A','priv', NULL,'none',false,'B''s private section (leaked before)'),
 (65,'I','A','other',NULL,'none',true, 'another case (as before)'),
 (66,'I','C','priv', NULL,'row', true, 'Quick View share'),
 (67,'I','C','vis',  NULL,'row', true, 'no hides'),
 (68,'I','G','top',  NULL,'none',false,'hidden from G (leaked before)'),
 (69,'I','S','top',  NULL,'row', true, 'super admin'),
 (70,'I','S','fh',   NULL,'none',true, 'super admin, file hide (as before)'),
 (71,'I','E','vis',  NULL,'row', true, 'access ended: unchanged, this procedure tests any team row (residual, route checks)'),
 (72,'I','N','vis',  NULL,'none',true, 'not on the case (as before)'),
 (73,'I','X','vis',  NULL,'none',true, 'no UserMaster row (as before)'),
 (74,'I','A','later',NULL,'none',false,'below hidden SUB (leaked before)'),
 (75,'I','A','pa',   NULL,'row', true, 'assigned into VIS'),
 (76,'I','A','ph',   NULL,'none',false,'assigned only into hidden TOP (leaked before)'),
 (77,'I','B','priv', NULL,'row', true, 'own'),
 (78,'I','D','priv', NULL,'row', true, 'section share'),
 -- et_doc_visible on its own (no membership test)
 (81,'V','A','top',  NULL,'false',false,'hidden'),
 (82,'V','A','vis',  NULL,'true', false,'visible'),
 (83,'V','S','top',  NULL,'true', false,'super admin'),
 (84,'V','S','fh',   NULL,'false',false,'file hide'),
 (85,'V','C','priv', NULL,'true', false,'Quick View share'),
 (86,'V','A','ph',   NULL,'false',false,'assigned only into a hidden folder'),
 (87,'V','N','vis',  NULL,'true', false,'shared section; membership is the caller''s test'),
 (88,'V','nobody','vis',NULL,'false',false,'no caller'),
 (89,'V','A','nodoc',NULL,'false',false,'no such document');

CREATE TEMP TABLE before AS SELECT c.n, r.* FROM calls c, LATERAL pg_temp.run(c.kind, c.who, c.doc, c.cas) r;
SELECT count(*) AS recentfiles_before FROM "RecentFiles" \gset

\if :{?migration}
\echo == applying :migration
\i :migration
\else
\echo == no -v migration: checking the state in place (RED run)
\endif

CREATE TEMP TABLE after AS SELECT c.n, r.* FROM calls c, LATERAL pg_temp.run(c.kind, c.who, c.doc, c.cas) r;

CREATE TEMP TABLE results(name text, ok boolean, detail text);
INSERT INTO results
SELECT format('call %s %s %s %s%s: %s', c.n, c.kind, c.who, c.doc, coalesce(' in ' || c.cas, ''), c.why),
       a.answer = CASE WHEN c.kind IN ('G', 'T') THEN format('{"allowed": %s}', CASE c.want WHEN 't' THEN 'true' ELSE 'false' END) ELSE c.want END,
       format('got %s; want %s', a.answer, c.want)
  FROM calls c JOIN after a USING (n);
INSERT INTO results
SELECT format('parity %s %s %s %s', c.n, c.kind, c.who, c.doc), b.answer = a.answer AND b.fp IS NOT DISTINCT FROM a.fp,
       format('before %s %s / after %s %s', b.answer, b.fp, a.answer, a.fp)
  FROM calls c JOIN before b USING (n) JOIN after a USING (n) WHERE c.parity;
INSERT INTO results
SELECT 'the gate writes nothing (RecentFiles)', count(*) = :recentfiles_before, format('%s rows', count(*)) FROM "RecentFiles";
INSERT INTO results
SELECT 'jit off: ' || f, coalesce((SELECT 'jit=off' = ANY (p.proconfig) FROM pg_proc p WHERE p.oid = to_regprocedure(f)), false), 'proconfig'
  FROM unnest(ARRAY['public.et_individual_doc_info(json,refcursor)', 'public.et_can_access_filedata(json,refcursor)',
                    'public.et_doc_visible(uuid,uuid)']) f;

\pset footer off
SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, CASE WHEN ok THEN '' ELSE detail END AS detail FROM results ORDER BY ok, name;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM results \gset
\echo == :passed passed, :failed failed
DO $end$
BEGIN
  IF (SELECT count(*) FROM results WHERE NOT ok) > 0 THEN
    RAISE EXCEPTION 'S2 doc-open test: % check(s) failed', (SELECT count(*) FROM results WHERE NOT ok);
  END IF;
END $end$;
