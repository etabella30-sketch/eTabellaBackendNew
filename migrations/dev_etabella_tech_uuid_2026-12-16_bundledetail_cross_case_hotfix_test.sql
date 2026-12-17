-- =====================================================================================================================
-- TEST for dev_etabella_tech_uuid_2026-12-16_bundledetail_cross_case_hotfix.sql. SCRATCH DATABASES ONLY
-- (etabella_scratch_bdx*: schema-only copy of the isolated stack + production's et_bundledetail body, md5 7884e80a CR-less).
-- Run from this folder: psql -d etabella_scratch_bdx -v ON_ERROR_STOP=1 -f <this file>. It \ir's the migration and the
-- rollback. Expected: B0 shows the leak on the old body (RED), T1-T6 PASS after the hotfix, R1-R2 show the rollback
-- brings the old body (and the leak) back, then the hotfix is applied again (scratch left fixed).
-- Fixture: case A (section SA, folder FA), case B (section SB, folder FB); member U1 of case A, assigner U2.
-- =====================================================================================================================
\set ON_ERROR_STOP on
DO $chk$ BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_bdx%' THEN RAISE EXCEPTION 'test is for etabella_scratch_bdx* only'; END IF;
END $chk$;
SET client_min_messages = warning;

INSERT INTO public."UserMaster"("nUserid", "isAdmin") VALUES
  ('a0000000-0000-0000-0000-0000000000a1', false), ('a0000000-0000-0000-0000-0000000000a2', false)
ON CONFLICT DO NOTHING;
INSERT INTO public."SectionMaster"("nSectionid", "nCaseid", "cFoldertype") VALUES
  ('5a000000-0000-0000-0000-0000000000aa', 'ca000000-0000-0000-0000-00000000000a', 'MB'),
  ('5b000000-0000-0000-0000-0000000000bb', 'cb000000-0000-0000-0000-00000000000b', 'MB')
ON CONFLICT DO NOTHING;
INSERT INTO public."BundleMaster"("nBundleid", "nSectionid", "cBundlename", "cBundletag") VALUES
  ('fa000000-0000-0000-0000-0000000000fa', '5a000000-0000-0000-0000-0000000000aa', 'Folder A', 'A'),
  ('fb000000-0000-0000-0000-0000000000fb', '5b000000-0000-0000-0000-0000000000bb', 'Folder B', 'B')
ON CONFLICT DO NOTHING;
INSERT INTO public."BundleDetail"("nBundledetailid", "nSectionid", "nBundleid", "cFilename", "cTab", "cStatus", "cFiletype") VALUES
  ('da000000-0000-0000-0000-0000000000a1', '5a000000-0000-0000-0000-0000000000aa', 'fa000000-0000-0000-0000-0000000000fa', 'A1.pdf', 'A1', 'C', 'pdf'),
  ('da000000-0000-0000-0000-0000000000a0', '5a000000-0000-0000-0000-0000000000aa', NULL, 'A0.pdf', 'A0', 'C', 'pdf'),
  ('da000000-0000-0000-0000-0000000000a2', '5a000000-0000-0000-0000-0000000000aa', 'fa000000-0000-0000-0000-0000000000fa', 'A2.pdf', 'A2', 'C', 'pdf'),
  ('db000000-0000-0000-0000-0000000000b1', '5b000000-0000-0000-0000-0000000000bb', 'fb000000-0000-0000-0000-0000000000fb', 'B1-OTHER-CASE.pdf', 'B1', 'C', 'pdf'),
  ('db000000-0000-0000-0000-0000000000b0', '5b000000-0000-0000-0000-0000000000bb', NULL, 'B0-OTHER-CASE.pdf', 'B0', 'C', 'pdf')
ON CONFLICT DO NOTHING;
-- U2 assigned A2 to the root of section A (a legitimate "shared" row that the no-key path should still return)
INSERT INTO public."BDAssignment"("nBundledetailid", "nSectionid", "nBundleid", "nUserid")
SELECT 'da000000-0000-0000-0000-0000000000a2', '5a000000-0000-0000-0000-0000000000aa', NULL, 'a0000000-0000-0000-0000-0000000000a2'
WHERE NOT EXISTS (SELECT 1 FROM public."BDAssignment" WHERE "nBundledetailid" = 'da000000-0000-0000-0000-0000000000a2');

CREATE TEMP TABLE bdx_res(phase text, label text, fp text, n int, other_case int, ids text);
CREATE OR REPLACE FUNCTION pg_temp.bdx_run(ph text, lbl text, p json) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; acc text := ''; n int := 0; oc int := 0; ids text := '';
BEGIN
  SELECT x INTO c FROM public.et_bundledetail(p, 'bdx') x;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND;
    n := n + 1; acc := acc || r::text || E'\n'; ids := ids || coalesce(r."cTab", '?') || ' ';
    IF r."nBundledetailid"::text LIKE 'db%' THEN oc := oc + 1; END IF;
  END LOOP; CLOSE c;
  INSERT INTO bdx_res VALUES (ph, lbl, md5(acc), n, oc, ids);
END $f$;
CREATE OR REPLACE FUNCTION pg_temp.bdx_all(ph text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE base jsonb := '{"nSectionid":"5a000000-0000-0000-0000-0000000000aa","nMasterid":"a0000000-0000-0000-0000-0000000000a1","pageNumber":1,"cFiletype":"ALL","cSortby":"cTab","cSorttype":"ASC"}';
BEGIN
  PERFORM pg_temp.bdx_run(ph, 'no nBundleid key', base::json);
  PERFORM pg_temp.bdx_run(ph, 'folder FA', (base || '{"nBundleid":"fa000000-0000-0000-0000-0000000000fa"}')::json);
  PERFORM pg_temp.bdx_run(ph, 'explicit null (FE root)', (base || '{"nBundleid":null}')::json);
END $f$;
CREATE OR REPLACE FUNCTION pg_temp.bdx_md5() RETURNS text LANGUAGE sql AS $f$
  SELECT md5(replace(pg_get_functiondef(p.oid), E'\r', '')) FROM pg_proc p WHERE p.proname = 'et_bundledetail' AND p.pronamespace = 'public'::regnamespace
$f$;
CREATE OR REPLACE FUNCTION pg_temp.bdx_say(t text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN RAISE WARNING '% %: %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, t, detail; END $f$;

-- ---------- before: production's body ----------
DO $b$ BEGIN IF pg_temp.bdx_md5() <> '7884e80a419082dcbb673df41bfdf646' THEN RAISE EXCEPTION 'scratch does not hold production''s body'; END IF; END $b$;
SELECT pg_temp.bdx_all('before');
SELECT pg_temp.bdx_say('B0 (RED expected) no-key returns no other-case rows on the OLD body', other_case = 0,
       format('other-case rows %s, tabs %s', other_case, ids)) FROM bdx_res WHERE phase = 'before' AND label = 'no nBundleid key';

-- ---------- hotfix ----------
\ir dev_etabella_tech_uuid_2026-12-16_bundledetail_cross_case_hotfix.sql
SET client_min_messages = warning;
SELECT pg_temp.bdx_all('after');
SELECT pg_temp.bdx_say('T1 no-key returns no other-case rows', other_case = 0, format('other-case rows %s, tabs %s', other_case, ids))
  FROM bdx_res WHERE phase = 'after' AND label = 'no nBundleid key';
SELECT pg_temp.bdx_say('T2 no-key still returns section A rows (A0, A1, A2)', ids LIKE '%A0%' AND ids LIKE '%A1%' AND ids LIKE '%A2%', ids)
  FROM bdx_res WHERE phase = 'after' AND label = 'no nBundleid key';
SELECT pg_temp.bdx_say('T3 ' || a.label || ' byte-identical', a.fp = b.fp, format('rows %s / %s', b.n, a.n))
  FROM bdx_res a JOIN bdx_res b ON b.label = a.label AND b.phase = 'before' WHERE a.phase = 'after' AND a.label <> 'no nBundleid key';
SELECT pg_temp.bdx_say('T4 body md5 is the hotfix''s', pg_temp.bdx_md5() = '087cc9f02b5dc62656ca798b796b79bb', pg_temp.bdx_md5());
\ir dev_etabella_tech_uuid_2026-12-16_bundledetail_cross_case_hotfix.sql
SET client_min_messages = warning;
SELECT pg_temp.bdx_say('T5 second run harmless', pg_temp.bdx_md5() = '087cc9f02b5dc62656ca798b796b79bb', pg_temp.bdx_md5());

-- ---------- rollback ----------
\ir dev_etabella_tech_uuid_2026-12-16_bundledetail_cross_case_hotfix_rollback.sql
SET client_min_messages = warning;
SELECT pg_temp.bdx_all('rolled back');
SELECT pg_temp.bdx_say('R1 rollback restores production''s body', pg_temp.bdx_md5() = '7884e80a419082dcbb673df41bfdf646', pg_temp.bdx_md5());
SELECT pg_temp.bdx_say('R2 rollback results equal the old body''s (' || a.label || ')', a.fp = b.fp, format('rows %s / %s', b.n, a.n))
  FROM bdx_res a JOIN bdx_res b ON b.label = a.label AND b.phase = 'before' WHERE a.phase = 'rolled back';

-- leave the scratch fixed
\ir dev_etabella_tech_uuid_2026-12-16_bundledetail_cross_case_hotfix.sql
SET client_min_messages = warning;
SELECT pg_temp.bdx_say('T6 re-applied after rollback', pg_temp.bdx_md5() = '087cc9f02b5dc62656ca798b796b79bb', pg_temp.bdx_md5());
