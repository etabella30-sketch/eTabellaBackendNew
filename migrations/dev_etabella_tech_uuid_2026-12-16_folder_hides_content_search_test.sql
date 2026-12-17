-- Test of dev_etabella_tech_uuid_2026-12-16_folder_hides_content_search.sql (finding S2, Phase 2 part 3: the content
-- search list. Elasticsearch finds the documents; elastic.et_advance_search turns the hits into the rows the browser shows
-- (name, tab, exhibit number, storage path, pages) and tested neither case membership, folder hides, file hides nor
-- private sections). Runs ONLY in a new database whose name starts with etabella_scratch_s2_c and whose tables are
-- empty: a schema-only copy of the isolated stack's database with Phase 1 and the doc-open script in place, for example
--   createdb etabella_scratch_s2_c1 && pg_restore -s -d etabella_scratch_s2_c1 <a directory dump of etabella>
--   psql -d etabella_scratch_s2_c1 -f dev_etabella_tech_uuid_2026-12-16_search_folder_hides.sql   (Phase 1 helpers)
--   psql -d etabella_scratch_s2_c1 -f dev_etabella_tech_uuid_2026-12-16_folder_hides_doc_open.sql (et_doc_visible)
--   psql -d etabella_scratch_s2_c1 -v before=<the content-search rollback> -v migration=<the content-search migration>
--        -f <this file>                                                         (GREEN: every check PASS)
--   ... the same without -v migration                                          (RED: production's body, checks FAIL)
-- -v before puts production's elastic.et_advance_search in place. The fixture is the doc-open test's (fixed ids starting
-- 5e2; see that file for the folders, hides, shares and people). Every call passes all fixture documents as hits, each
-- with its own match count, so the order of the rows is fixed. Each check prints PASS or FAIL; the run ends with an
-- error when any check failed. Nothing outside the fixture is read or written.
\set ON_ERROR_STOP 1
SET client_min_messages = warning;
SET statement_timeout = '20s';

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s2\_c%' THEN
    RAISE EXCEPTION 'This test runs only in a new database whose name starts with etabella_scratch_s2_c, not "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM "BundleMaster") OR EXISTS (SELECT 1 FROM "BundleDetail") OR EXISTS (SELECT 1 FROM "UserMaster") THEN
    RAISE EXCEPTION '% is not empty: use a new schema-only copy.', current_database();
  END IF;
  IF to_regprocedure('public.et_doc_visible(uuid,uuid)') IS NULL OR to_regprocedure('public.et_case_access_ended(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply Phase 1 (search_folder_hides) and the doc-open script (folder_hides_doc_open) to this scratch database first.';
  END IF;
END $guard$;

\if :{?before}
\echo == installing the production state from :before
\i :before
\else
\echo == -v before is required (the content-search rollback script = the production state)
DO $$ BEGIN RAISE EXCEPTION 'missing -v before'; END $$;
\endif

SELECT md5(replace(pg_get_functiondef('elastic.et_advance_search(json,refcursor)'::regprocedure), chr(13), '')) AS advance_search_md5;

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
 ('nodoc','5e2d0000-0000-4000-8000-0000000000ff'),
 ('MB','5e250000-0000-4000-8000-000000000001'),('CBB','5e250000-0000-4000-8000-00000000000b');
CREATE FUNCTION pg_temp.i(k text) RETURNS uuid LANGUAGE sql STABLE AS $f$ SELECT id FROM ids WHERE ids.k = $1 $f$;

-- the hits Elasticsearch would send: every fixture document (and one id that does not exist), match counts all different
CREATE TEMP TABLE hits(k text PRIMARY KEY, matches int);
INSERT INTO hits VALUES ('nodoc',13),('top',12),('sub',11),('later',10),('vis',9),('fh',8),('loop',7),('priv',6),('root',5),
                        ('other',4),('dup',3),('pa',2),('ph',1);

-- one call: the rows in the order the cursor gives them (keys), and a fingerprint of the rows with every column
CREATE FUNCTION pg_temp.run(who text, cas text, sec text, OUT keys text, OUT fp text) LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; acc text := ''; ks text[] := '{}'; p jsonb;
BEGIN
  p := jsonb_build_object('nCaseid', pg_temp.i(cas),
                          'jFiles', (SELECT jsonb_agg(jsonb_build_object('nBundledetailid', pg_temp.i(h.k), 'matches', h.matches) ORDER BY h.matches DESC) FROM hits h));
  IF who IS NOT NULL THEN p := p || jsonb_build_object('nMasterid', pg_temp.i(who)); END IF;
  IF sec IS NOT NULL THEN p := p || jsonb_build_object('nSectionid', pg_temp.i(sec)); END IF;
  SELECT elastic.et_advance_search(p::json, 'adv') INTO c;
  LOOP
    FETCH c INTO r; EXIT WHEN NOT FOUND;
    ks := ks || (SELECT i.k FROM ids i WHERE i.id = (to_jsonb(r) ->> 'nBundledetailid')::uuid);
    acc := acc || to_jsonb(r)::text || E'\n';
  END LOOP;
  CLOSE c;
  keys := array_to_string(ks, ',');
  fp := md5(acc);
END $f$;

-- want = the rows after the migration, in order. parity = the same rows, columns and order as production's body.
CREATE TEMP TABLE calls(n int PRIMARY KEY, who text, cas text, sec text, want text, parity boolean, why text);
INSERT INTO calls VALUES
 ( 1,'A','K', NULL,'vis,root,dup,pa',                                false,'hides TOP, SUB, LX; file hide on fh; priv/ph are B''s; top shared by Quick View but its folder is hidden'),
 ( 2,'A','K', 'MB','vis,root,dup',                                   false,'the same, Master Bundle only'),
 ( 3,'A','K', 'CBB','pa',                                            false,'B''s private section: only the document assigned into VIS'),
 ( 4,'B','K', NULL,'top,sub,later,vis,fh,loop,priv,root,dup,pa,ph',  true, 'no hides, owns CBB'),
 ( 5,'C','K', NULL,'top,sub,later,vis,fh,loop,priv,root,dup,pa,ph',  true, 'no hides; priv by Quick View share, pa/ph assigned into MB'),
 ( 6,'D','K', NULL,'top,sub,later,vis,fh,loop,priv,root,dup,pa,ph',  true, 'section share of CBB'),
 ( 7,'F','K', NULL,'top,sub,later,vis,fh,loop,priv,root,dup,pa,ph',  true, 'folder share of CB1'),
 ( 8,'G','K', NULL,'vis,fh,loop,priv,root,dup,pa,ph',                false,'hides TOP; section share of CBB, so ph (own folder CB1) stays'),
 ( 9,'S','K', NULL,'top,sub,later,vis,loop,priv,root,dup,pa,ph',     false,'super admin: folder hides do not limit, the file hide on fh does'),
 (10,'E','K', NULL,'',                                               false,'access ended yesterday'),
 (11,'I','K', NULL,'',                                               false,'inactive team row'),
 (12,'N','K', NULL,'',                                               false,'not on the case'),
 (13,'X','K', NULL,'top,sub,later,vis,fh,loop,root,dup,pa,ph',       false,'active team row, no UserMaster row: not priv'),
 (14,'A','K2',NULL,'',                                               false,'A is not on K2'),
 (15,'S','K2',NULL,'other',                                          true, 'super admin, the other case'),
 (16,NULL,'K',NULL,'top,sub,later,vis,fh,loop,priv,root,dup,pa,ph',  true, 'no nMasterid: unchanged (see the migration header)'),
 (17,'C','K', 'MB','top,sub,later,vis,fh,loop,root,dup',             true, 'no hides, Master Bundle only'),
 (18,'B','K', 'CBB','priv,pa,ph',                                    true, 'own private section');

CREATE TEMP TABLE before AS SELECT c.n, r.* FROM calls c, LATERAL pg_temp.run(c.who, c.cas, c.sec) r;

\if :{?migration}
\echo == applying :migration
\i :migration
\else
\echo == no -v migration: checking production's body in place (RED run)
\endif

CREATE TEMP TABLE after AS SELECT c.n, r.* FROM calls c, LATERAL pg_temp.run(c.who, c.cas, c.sec) r;

CREATE TEMP TABLE checks(name text, ok boolean, detail text);
INSERT INTO checks
SELECT format('call %s %s in %s%s: rows', c.n, coalesce(c.who, 'nobody'), c.cas, coalesce(' section ' || c.sec, '')),
       a.keys = c.want, format('want [%s] got [%s] (before [%s]); %s', c.want, a.keys, b.keys, c.why)
  FROM calls c JOIN before b USING (n) JOIN after a USING (n);
INSERT INTO checks
SELECT format('call %s %s: same rows, columns and order as before', c.n, coalesce(c.who, 'nobody')), b.fp = a.fp,
       format('before %s / after %s', b.fp, a.fp)
  FROM calls c JOIN before b USING (n) JOIN after a USING (n) WHERE c.parity;
-- the same rule as the open-document gate: a row is kept exactly when the caller is on the case (or a super admin)
-- and et_doc_visible lets them see the document
INSERT INTO checks
SELECT format('call %s %s: rows = member and et_doc_visible', c.n, c.who),
       a.keys = coalesce((SELECT string_agg(h.k, ',' ORDER BY h.matches DESC) FROM hits h
                           WHERE h.k = ANY (string_to_array(b.keys, ','))
                             AND (coalesce((SELECT u."isAdmin" FROM "UserMaster" u WHERE u."nUserid" = pg_temp.i(c.who)), false)
                                  OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = pg_temp.i(c.cas) AND t."nUserid" = pg_temp.i(c.who)
                                               AND t."cStatus" = 'A' AND NOT public.et_case_access_ended(pg_temp.i(c.who), pg_temp.i(c.cas))))
                             AND public.et_doc_visible(pg_temp.i(c.who), pg_temp.i(h.k))), ''),
       format('got [%s]', a.keys)
  FROM calls c JOIN before b USING (n) JOIN after a USING (n) WHERE c.who IS NOT NULL;
INSERT INTO checks
SELECT 'elastic.et_advance_search runs with jit off',
       coalesce((SELECT 'jit=off' = ANY (p.proconfig) FROM pg_proc p WHERE p.oid = 'elastic.et_advance_search(json,refcursor)'::regprocedure), false), NULL;

SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, CASE WHEN ok THEN NULL ELSE detail END AS detail FROM checks ORDER BY ok, name;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM checks \gset
\echo == :passed passed, :failed failed
DO $end$
BEGIN
  IF (SELECT count(*) FROM checks WHERE NOT ok) > 0 THEN
    RAISE EXCEPTION 'S2 content-search test: % check(s) failed', (SELECT count(*) FROM checks WHERE NOT ok);
  END IF;
END $end$;
