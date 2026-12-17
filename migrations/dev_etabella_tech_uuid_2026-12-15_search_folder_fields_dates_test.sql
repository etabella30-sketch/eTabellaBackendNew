-- Test of dev_etabella_tech_uuid_2026-12-15_search_folder_fields_dates.sql on the isolated test stack (database etabella) after the script, inside a
-- transaction that is rolled back (it creates temporary functions only). Case/section ids are the isolated stack's.
-- Expected (2026-12-15): EXH ... 1; S expected files 4609 and "S no text" total 5245 (4609 files + 636 folders);
-- S zero id = A t; S folder of another section 0; F ... t / 0 for the injection; D range total = D expected (152);
-- N ... t (no cSearch key = an empty keyword).
BEGIN;
\set ON_ERROR_STOP 1
SET client_min_messages = warning;
CREATE FUNCTION pg_temp.fp(p json) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; acc text := ''; n int := 0;
BEGIN
  SELECT x INTO c FROM public.et_bundledetail_search(p, 'fpc') x;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; acc := acc || r::text || E'\n'; n := n + 1; END LOOP;
  CLOSE c;
  RETURN n || ' ' || md5(acc);
END $f$;
CREATE FUNCTION pg_temp.res(p json) RETURNS TABLE(id uuid, folder uuid, cname text, ctab text, cexh text, total int) LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record;
BEGIN
  SELECT x INTO c FROM public.et_bundledetail_search(p, 'rc') x;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND;
    id := r."nBundledetailid"; folder := r."nBundleid"; cname := r."cName"; ctab := r."cTab"; cexh := r."cExhibitno"; total := r."nResultTotal";
    RETURN NEXT;
  END LOOP;
  CLOSE c;
END $f$;
CREATE FUNCTION pg_temp.q(sec text, extra json) RETURNS json LANGUAGE sql AS $f$
  SELECT (jsonb_build_object('nSectionid', sec, 'nMasterid', '7c987b4c-8228-4254-b6ed-d265be6ffa23', 'nUserid', '7c987b4c-8228-4254-b6ed-d265be6ffa23',
          'pageNumber', 1, 'cFiletype', 'ALL', 'cSortby', 'cTab', 'cSorttype', 'ASC', 'searchName', 'C', 'contentType', 'All', 'cSearch', '')
          || extra::jsonb)::json
$f$;
CREATE TEMP TABLE calls(n serial, sec text, extra json);
INSERT INTO calls(sec, extra) VALUES
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"A3"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"Procedural Order"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"Tribunal''s"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"C-228"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"C228"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"A3","contentType":"cTab"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"C228","contentType":"cExhibitno"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order","contentType":"cFilename","searchName":"S"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order","searchName":"E"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order","cSortby":"cFilename","cSorttype":"DESC","pageNumber":2}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order","jFilter":"{\"cLocation\":\"T\",\"nBundleid\":\"95260758-01b5-405d-9946-6082d60569a2\"}"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order","jFilter":"{\"cLocation\":\"A\",\"jFTypes\":\"[\\\"pdf\\\"]\"}"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"2015"}'),
 ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"bundle"}'),
 ('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"letter"}'),
 ('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"letter","jFilter":"{\"cLocation\":\"T\",\"nBundleid\":\"915c3be0-f403-44ae-86b8-3fbaeeb475eb\"}"}'),
 ('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"mecon","pageNumber":3}'),
 ('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"","jFilter":"{\"cLocation\":\"T\",\"nBundleid\":\"97d27ef2-036a-4984-807d-0b9af5dadb50\"}"}');

CREATE TEMP TABLE before AS SELECT n, '' AS fp FROM calls WHERE false;
-- ===== today's calls (compare with the same calls on the body before) =====
SELECT 'CALL', n, pg_temp.fp(pg_temp.q(sec, extra)) FROM calls ORDER BY n;
CREATE TEMP TABLE after AS SELECT n, '' fp FROM calls WHERE false;
SELECT 'REGRESSION', count(*) FILTER (WHERE b.fp = a.fp) AS same, count(*) FILTER (WHERE b.fp <> a.fp) AS differ,
       string_agg(CASE WHEN b.fp <> a.fp THEN b.n || ':' || b.fp || '->' || a.fp END, ' ; ') FROM before b JOIN after a USING (n);
-- ===== exhibit number without separators in the All search =====
SELECT 'EXH C228 All', count(*), bool_and(cexh ILIKE 'C-228' OR ctab ILIKE '%228%' OR cname ILIKE '%228%') FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"C228"}'));
SELECT 'EXH C228 finds C-228', count(*) FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"C228"}')) WHERE cexh = 'C-228';
SELECT 'EXH r 088 7 finds R-088.7', count(*) FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"r 088 7"}')) WHERE cexh = 'R-088.7';
-- ===== S = folder and every folder below =====
WITH RECURSIVE t AS (SELECT '915c3be0-f403-44ae-86b8-3fbaeeb475eb'::uuid id UNION SELECT c."nBundleid" FROM "BundleMaster" c JOIN t ON c."nParentBundleid" = t.id),
 r AS (SELECT * FROM pg_temp.res(pg_temp.q('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"letter","jFilter":"{\"cLocation\":\"S\",\"nBundleid\":\"915c3be0-f403-44ae-86b8-3fbaeeb475eb\"}"}')))
SELECT 'S subtree', count(*) rows_page, max(total) total, bool_and(folder IN (SELECT id FROM t)) all_in_tree,
  (SELECT max(total) FROM pg_temp.res(pg_temp.q('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"letter","jFilter":"{\"cLocation\":\"T\",\"nBundleid\":\"915c3be0-f403-44ae-86b8-3fbaeeb475eb\"}"}'))) t_total,
  (SELECT max(total) FROM pg_temp.res(pg_temp.q('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"letter"}'))) a_total FROM r;
WITH RECURSIVE t AS (SELECT '915c3be0-f403-44ae-86b8-3fbaeeb475eb'::uuid id UNION SELECT c."nBundleid" FROM "BundleMaster" c JOIN t ON c."nParentBundleid" = t.id)
SELECT 'S expected files', count(*) FROM "BundleDetail" bd LEFT JOIN "BDPermission" bp ON bp."nUserid"='7c987b4c-8228-4254-b6ed-d265be6ffa23' AND bp."nBundledetailid"=bd."nBundledetailid"
 WHERE bd."nBundleid" IN (SELECT id FROM t) AND bd."cStatus"='C' AND bp."nBDPid" IS NULL;
SELECT 'S no text, file rows', count(*) FILTER (WHERE id IS NOT NULL), max(total) FROM pg_temp.res(pg_temp.q('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"","jFilter":"{\"cLocation\":\"S\",\"nBundleid\":\"915c3be0-f403-44ae-86b8-3fbaeeb475eb\"}"}'));
SELECT 'S zero id = A', pg_temp.fp(pg_temp.q('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"letter","jFilter":"{\"cLocation\":\"S\",\"nBundleid\":\"00000000-0000-0000-0000-000000000000\"}"}'))
   = pg_temp.fp(pg_temp.q('b375d44e-7cc1-4b07-9166-a2d6ac457325','{"cSearch":"letter","jFilter":"{\"cLocation\":\"A\"}"}'));
SELECT 'S folder of another section', count(*) FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"letter","jFilter":"{\"cLocation\":\"S\",\"nBundleid\":\"915c3be0-f403-44ae-86b8-3fbaeeb475eb\"}"}'));
-- ===== fields =====
SELECT 'F tab A3', count(*), bool_and(lower(ctab) LIKE '%a3%'), bool_and(id IS NOT NULL) FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cFields":"{\"cTab\":\"A3\"}"}'));
SELECT 'F tab A + name procedural', count(*), bool_and(lower(ctab) LIKE '%a%' AND lower(cname) LIKE '%procedural%') FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cFields":"{\"cTab\":\"A\",\"cFilename\":\"procedural\"}"}'));
SELECT 'F exhibit c228', count(*), bool_and(cexh = 'C-228') FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cFields":"{\"cExhibitno\":\"c228\"}"}'));
SELECT 'F keyword + field', count(*), bool_and(lower(ctab) LIKE '%a%') FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order","cFields":"{\"cTab\":\"A\"}"}'));
SELECT 'F quote', count(*) FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cFields":"{\"cFilename\":\"Tribunal''s\"}"}'));
SELECT 'F injection value', count(*) FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cFields":"{\"cTab\":\"x'') or true --\"}"}'));
SELECT 'F unknown key ignored', pg_temp.fp(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order","cFields":"{\"cTab\\\" or 1=1 --\":\"x\",\"nBundleid\":\"y\"}"}'))
   = pg_temp.fp(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order"}'));
SELECT 'F empty values ignored', pg_temp.fp(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order","cFields":"{\"cTab\":\"  \"}"}'))
   = pg_temp.fp(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"order"}'));
SELECT 'F no folders', count(*) FILTER (WHERE id IS NULL) FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"bundle","cFields":"{\"cFilename\":\"a\"}"}'));
-- ===== dates =====
SELECT 'D range', count(*), max(total), bool_and(bd.start_date BETWEEN '2015-01-01' AND '2016-12-31') FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"dFrom":"2015-01-01","dTo":"2016-12-31"}')) r JOIN "BundleDetail" bd ON bd."nBundledetailid" = r.id;
SELECT 'D expected', count(*) FROM "BundleDetail" bd LEFT JOIN "BDPermission" bp ON bp."nUserid"='7c987b4c-8228-4254-b6ed-d265be6ffa23' AND bp."nBundledetailid"=bd."nBundledetailid"
 WHERE bd."nSectionid"='d6e2c4f3-2687-4bb3-bb30-4ca4e4682899' AND bd."cStatus"='C' AND bp."nBDPid" IS NULL AND bd.start_date BETWEEN '2015-01-01' AND '2016-12-31';
SELECT 'D from only', count(*), bool_and(bd.start_date >= '2020-01-01') FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"dFrom":"2020-01-01"}')) r JOIN "BundleDetail" bd ON bd."nBundledetailid" = r.id;
SELECT 'D no folders', count(*) FILTER (WHERE id IS NULL) FROM pg_temp.res(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cSearch":"bundle","dFrom":"1900-01-01"}'));
-- N: no cSearch key at all (the page leaves an empty keyword out, e2e 12 found it 2026-12-15) = the same call with cSearch ''.
SELECT 'N fields, no keyword key', pg_temp.fp((pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cFields":"{\"cTab\":\"A3\",\"cFilename\":\"order\"}"}')::jsonb - 'cSearch')::json)
     = pg_temp.fp(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"cFields":"{\"cTab\":\"A3\",\"cFilename\":\"order\"}"}'));
SELECT 'N dates, no keyword key', pg_temp.fp((pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"dFrom":"2015-01-01","dTo":"2015-12-31"}')::jsonb - 'cSearch')::json)
     = pg_temp.fp(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{"dFrom":"2015-01-01","dTo":"2015-12-31"}'));
SELECT 'N nothing, no keyword key', pg_temp.fp((pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{}')::jsonb - 'cSearch')::json)
     = pg_temp.fp(pg_temp.q('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899','{}'));

ROLLBACK;
