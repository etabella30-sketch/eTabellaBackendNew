-- =====================================================================================================================
-- APPLIED to etabella_tech_uuid on 2026-12-14 with the owner's approval of this exact script (SQL below unchanged).
--
-- Admin > Case > Documents, 2026-12-14 (plan: eTabella angular 21/qa-reports/tab-reference-assign-2026-12-14/PLAN.md):
--   A. Smart A-Z: the default order of sibling folders understands numbers, number words, ordinals, months and roman
--      numerals ("Two" before "Ten", "April 2021" before "January 2022", "Volume IV" before "Volume IX").
--   B. Arrange sub-folders: a saved custom order of the sub-folders of one folder (or of the top of a section).
--   C. Number tabs below a folder: one running counter from the folder's reference, folder depth ignored, as the
--      client numbers its bundles (A11.2, A11.2.1, A11.2.2 ... however deep the file is).
--
-- Procedures (coreapi db.executeRef('<key>') -> public.et_<key>(json, refcursor)). Each checks that the caller
-- (nMasterid) is a super admin ("UserMaster"."isAdmin") or holds the Case Admin role, active, in the case, and that the
-- section and folder belong to that case. Any refusal changes nothing (msg -1, value).
--   et_admin_folder_order_get    {nMasterid, nCaseid, nSectionid, nParentBundleid|null}             read only
--   et_admin_folder_order_save   {... + jOrder: [nBundleid, ...]}                                   FolderOrder + log
--   et_admin_folder_order_reset  {nMasterid, nCaseid, nSectionid, nParentBundleid|null}             back to A-Z + log
--   et_admin_autotab_preview     {nMasterid, nCaseid, nSectionid, nBundleid, cStart?, cSeparator?,
--                                 cCover?, cFiles?, cScope?, bFolderRefs?}                          read only
--   et_admin_autotab_apply       {the preview's request + cFingerprint, cSource?}                   tabs + refs + log
--   et_admin_autotab_undo        {nMasterid, nCaseid, nRunid}                                       tabs + refs + log
-- Tab and reference changes are logged first in "Batchlog"/"BatchlogDetail" (the 12-07 "Edit columns" format).
--
-- Changes. Everything is NEW: nothing that exists is replaced, altered or dropped, and no row is written when the
-- script runs (only when the procedures are called).
--   * 19 functions: et_smart_tokens, et_smart_number_words, et_smart_groups, et_smart_series, et_smart_sort_key,
--     et_sibling_smart_order, et_admin_section_refusal, et_folder_order_request, et_folder_effective_order,
--     et_folder_order_json, et_admin_folder_order_get / _save / _reset, et_autotab_plan, et_autotab_request,
--     et_autotab_build, et_admin_autotab_preview / _apply / _undo.
--   * 3 tables, no foreign keys, rows never deleted: "FolderOrder" (the saved order of one parent folder),
--     "FolderOrderLog" (every save and reset), "AutotabRun" (each numbering run, old and new values, for undo);
--     2 indexes on them.
-- Re-runnable (CREATE OR REPLACE, IF NOT EXISTS). Refuses to run on any database but etabella_tech_uuid (and the
-- throwaway test databases).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-14_folder_order_autotab_rollback.sql: drops the 19 functions; drops each
--           new table only when it is empty (never data). Tabs and references already saved stay; their old values
--           are in "BatchlogDetail".
-- Concurrency: numbering runs and undos take one lock per case (new tabs are checked against the whole case); apply
-- holds every folder and live file below the folder, in id order, from before the numbering to the end.
-- Tests (throwaway database only): ..._test_smart_sort.sql, ..._test_folder_order.sql, ..._test_autotab.sql,
--           ..._test_rollback.sql, ..._test_concurrency.sh (two sessions, with ..._test_concurrency.sql).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

-- ---------------------------------------------------------------------------------------------------------------------
-- A. Smart A-Z (PLAN 3.1a). All four are IMMUTABLE: the same name always gives the same key, on any server, whatever
--    its locale (case folding is ASCII + a fixed Latin-1 table, comparison is meant for COLLATE "C").
-- ---------------------------------------------------------------------------------------------------------------------

-- The words of a name: runs of digits and runs of letters (any script), lower case, Latin accents removed, Arabic-Indic
-- digits read as 0-9, "1st"/"2nd"/"3rd"/"21th" read as the number. Everything else (spaces, punctuation, symbols)
-- separates words and is dropped.
CREATE OR REPLACE FUNCTION public.et_smart_tokens(cName text)
 RETURNS text[]
 LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $function$
  SELECT COALESCE(array_agg(m[1] ORDER BY o), '{}'::text[])
    FROM regexp_matches(
           regexp_replace(
             replace(replace(replace(replace(replace(
               translate(lower(translate(COALESCE(cName, ''), '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789') COLLATE "C"),
                         'ÀÁÂÃÄÅÇÈÉÊËÌÍÎÏÑÒÓÔÕÖØÙÚÛÜÝàáâãäåçèéêëìíîïñòóôõöøùúûüýÿ',
                         'aaaaaaceeeeiiiinoooooouuuuyaaaaaaceeeeiiiinoooooouuuuyy'),
               'ß', 'ss'), 'æ', 'ae'), 'Æ', 'ae'), 'œ', 'oe'), 'Œ', 'oe'),
             '([0-9])(st|nd|rd|th)(?![a-z])', '\1', 'g'),
           '[0-9]+|[^0-9\s\u0001-/:-@[-`{-¿×÷ -⁯←-⯿　-〿﹐-﹯！-／：-＠［-｀｛-･،؛؟٪-٭۔]+',
           'g') WITH ORDINALITY AS x(m, o)
$function$;

-- An English number word group starting at word p: "one" ... "nineteen", "twenty" ... "ninety", "twenty one",
-- "twenty-first", "one hundred (and) five", "first" ... "ninetieth", "hundredth". v = its value, nxt = the word after
-- it, ord = it ends with an ordinal word (nothing more is read after an ordinal). v is NULL when word p is none of these.
CREATE OR REPLACE FUNCTION public.et_smart_number_words(t text[], p int, OUT v int, OUT nxt int, OUT ord boolean)
 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE
AS $function$
DECLARE
  cw constant jsonb := '{"zero":0,"one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,
    "ten":10,"eleven":11,"twelve":12,"thirteen":13,"fourteen":14,"fifteen":15,"sixteen":16,"seventeen":17,
    "eighteen":18,"nineteen":19}';
  tw constant jsonb := '{"twenty":20,"thirty":30,"forty":40,"fifty":50,"sixty":60,"seventy":70,"eighty":80,"ninety":90}';
  ow constant jsonb := '{"first":1,"second":2,"third":3,"fourth":4,"fifth":5,"sixth":6,"seventh":7,"eighth":8,
    "ninth":9,"tenth":10,"eleventh":11,"twelfth":12,"thirteenth":13,"fourteenth":14,"fifteenth":15,"sixteenth":16,
    "seventeenth":17,"eighteenth":18,"nineteenth":19,"twentieth":20,"thirtieth":30,"fortieth":40,"fiftieth":50,
    "sixtieth":60,"seventieth":70,"eightieth":80,"ninetieth":90}';
  n int := COALESCE(cardinality(t), 0);
  pass int;
  q int := p;
  sv int; sn int; so boolean;
BEGIN
  v := NULL; nxt := p; ord := false;
  FOR pass IN 1..2 LOOP
    -- one "small" number (below 100) at word q
    sv := NULL;
    IF q BETWEEN 1 AND n THEN
      IF cw ? t[q] THEN
        sv := (cw ->> t[q])::int; sn := q + 1; so := false;
      ELSIF ow ? t[q] THEN
        sv := (ow ->> t[q])::int; sn := q + 1; so := true;
      ELSIF tw ? t[q] THEN
        sv := (tw ->> t[q])::int; sn := q + 1; so := false;
        IF q < n AND cw ? t[q + 1] AND (cw ->> t[q + 1])::int BETWEEN 1 AND 9 THEN
          sv := sv + (cw ->> t[q + 1])::int; sn := q + 2;
        ELSIF q < n AND ow ? t[q + 1] AND (ow ->> t[q + 1])::int BETWEEN 1 AND 9 THEN
          sv := sv + (ow ->> t[q + 1])::int; sn := q + 2; so := true;
        END IF;
      END IF;
    END IF;

    IF pass = 1 THEN
      IF sv IS NULL THEN RETURN; END IF;
      v := sv; nxt := sn; ord := so;
      -- "one hundred", "two hundredth"
      IF ord OR v NOT BETWEEN 1 AND 9 OR nxt > n OR t[nxt] NOT IN ('hundred', 'hundredth') THEN RETURN; END IF;
      v := v * 100; ord := (t[nxt] = 'hundredth'); nxt := nxt + 1;
      IF ord THEN RETURN; END IF;
      q := CASE WHEN nxt <= n AND t[nxt] = 'and' THEN nxt + 1 ELSE nxt END;
    ELSIF sv IS NOT NULL AND sv BETWEEN 1 AND 99 THEN
      -- "one hundred (and) five"
      v := v + sv; nxt := sn; ord := so;
    END IF;
  END LOOP;
END
$function$;

-- The groups of words in a name that the smart rules can read as a number, each with the text before it (its prefix,
-- which is how sibling series are matched): k = 'w' number words, 'm' a month (with its day and year when next to it),
-- 'r' a roman numeral (x = 'R' when it is made of 2+ of I, V, X), 'L' a single letter that is not a roman numeral
-- (only used to keep "A, B, C" series as letters). s, e = first and last word of the group; v = the value.
CREATE OR REPLACE FUNCTION public.et_smart_groups(t text[])
 RETURNS jsonb
 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE
AS $function$
DECLARE
  mw constant jsonb := '{"jan":1,"january":1,"feb":2,"february":2,"mar":3,"march":3,"apr":4,"april":4,"may":5,
    "jun":6,"june":6,"jul":7,"july":7,"aug":8,"august":8,"sep":9,"sept":9,"september":9,"oct":10,"october":10,
    "nov":11,"november":11,"dec":12,"december":12}';
  -- fixed phrases that stay words even inside a series (last number word + the word after it)
  stops constant text[] := ARRAY['third party', 'third parties', 'first instance', 'one off'];
  n int := COALESCE(cardinality(t), 0);
  nt text[];
  outg jsonb := '[]';
  i int := 1;
  e int; v bigint; mo int; yr int;
  pre text;
  nw record;
  c char; cv int; prev int; total int;
BEGIN
  IF n = 0 THEN RETURN outg; END IF;
  -- the words used for prefixes: numbers without leading zeros
  nt := ARRAY(SELECT CASE WHEN x ~ '^[0-9]+$' THEN COALESCE(NULLIF(ltrim(x, '0'), ''), '0') ELSE x END
                FROM unnest(t) WITH ORDINALITY AS u(x, o) ORDER BY o);

  WHILE i <= n LOOP
    pre := array_to_string(nt[1:i - 1], ' ');

    -- months: "2024 March", "15 March 2024", "March 15, 2024", "March 2024", "Apr-21", "March 5", "March".
    -- A number before a month is its day only when a year follows ("15 March 2024"); without one it stays a number
    -- ("VO-28 Feb": variation order 28, not 28 February).
    IF t[i] ~ '^[0-9]{4}$' AND t[i]::int BETWEEN 1900 AND 2099 AND i < n AND mw ? t[i + 1] THEN
      v := t[i]::bigint * 10000 + (mw ->> t[i + 1])::int * 100; e := i + 1;
    ELSIF t[i] ~ '^[0-9]{1,2}$' AND t[i]::int BETWEEN 1 AND 31 AND i + 2 <= n AND mw ? t[i + 1]
          AND t[i + 2] ~ '^[0-9]{4}$' AND t[i + 2]::int BETWEEN 1900 AND 2099 THEN
      v := t[i + 2]::bigint * 10000 + (mw ->> t[i + 1])::int * 100 + t[i]::int; e := i + 2;
    ELSIF mw ? t[i] THEN
      mo := (mw ->> t[i])::int;
      IF i + 2 <= n AND t[i + 1] ~ '^[0-9]{1,2}$' AND t[i + 1]::int BETWEEN 1 AND 31
         AND t[i + 2] ~ '^[0-9]{4}$' AND t[i + 2]::int BETWEEN 1900 AND 2099 THEN
        v := t[i + 2]::bigint * 10000 + mo * 100 + t[i + 1]::int; e := i + 2;
      ELSIF i < n AND t[i + 1] ~ '^[0-9]{4}$' AND t[i + 1]::int BETWEEN 1900 AND 2099 THEN
        v := t[i + 1]::bigint * 10000 + mo * 100; e := i + 1;
      ELSIF i < n AND t[i + 1] ~ '^[0-9]{2}$' THEN
        -- a 2-digit number right after a month is a year ("Apr-21"): 00-69 = 20xx, 70-99 = 19xx
        yr := t[i + 1]::int; yr := CASE WHEN yr <= 69 THEN 2000 + yr ELSE 1900 + yr END;
        v := yr::bigint * 10000 + mo * 100; e := i + 1;
      ELSIF i < n AND t[i + 1] ~ '^[1-9]$' THEN
        v := mo * 100 + t[i + 1]::int; e := i + 1;
      ELSE
        v := mo * 100; e := i;
      END IF;
    ELSE
      e := NULL;
    END IF;
    IF e IS NOT NULL THEN
      outg := outg || jsonb_build_object('s', i, 'e', e, 'k', 'm', 'v', v::text, 'p', pre);
      i := e + 1;
      CONTINUE;
    END IF;

    -- number words
    nw := et_smart_number_words(t, i);
    IF nw.v IS NOT NULL THEN
      IF (t[nw.nxt - 1] || ' ' || COALESCE(t[nw.nxt], '')) <> ALL (stops) THEN
        outg := outg || jsonb_build_object('s', i, 'e', nw.nxt - 1, 'k', 'w', 'v', nw.v::text, 'p', pre);
      END IF;
      i := nw.nxt;
      CONTINUE;
    END IF;

    -- roman numerals (whole word, valid form) and single letters
    IF t[i] ~ '^[ivxlcdm]+$' AND t[i] ~ '^m{0,3}(cm|cd|d?c{0,3})(xc|xl|l?x{0,3})(ix|iv|v?i{0,3})$' THEN
      total := 0; prev := 0;
      FOR k IN REVERSE length(t[i])..1 LOOP
        c := substr(t[i], k, 1);
        cv := CASE c WHEN 'i' THEN 1 WHEN 'v' THEN 5 WHEN 'x' THEN 10 WHEN 'l' THEN 50 WHEN 'c' THEN 100
                     WHEN 'd' THEN 500 ELSE 1000 END;
        IF cv < prev THEN total := total - cv; ELSE total := total + cv; prev := cv; END IF;
      END LOOP;
      outg := outg || jsonb_strip_nulls(jsonb_build_object('s', i, 'e', i, 'k', 'r', 'v', total::text, 'p', pre,
                                                           'x', CASE WHEN t[i] ~ '^[ivx]{2,}$' THEN 'R' END));
    ELSIF t[i] ~ '^[a-z]$' THEN
      outg := outg || jsonb_build_object('s', i, 'e', i, 'k', 'L', 'p', pre);
    END IF;
    i := i + 1;
  END LOOP;
  RETURN outg;
END
$function$;

-- The series a name could belong to, as '<kind>:<text before>' ('w:volume', 'r:', 'R:part', 'L:annex', 'm:report').
-- A sibling group turns a series on when 2+ siblings have it (et_sibling_smart_order).
CREATE OR REPLACE FUNCTION public.et_smart_series(cName text)
 RETURNS text[]
 LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $function$
  SELECT COALESCE(array_agg(c ORDER BY c COLLATE "C"), '{}'::text[])
    FROM (SELECT DISTINCT v.c
            FROM jsonb_array_elements(et_smart_groups(et_smart_tokens(cName))) AS g
           CROSS JOIN LATERAL (VALUES ((g ->> 'k') || ':' || (g ->> 'p')),
                                      (CASE WHEN g ->> 'x' = 'R' THEN 'R:' || (g ->> 'p') END)) AS v(c)
           WHERE v.c IS NOT NULL) AS d
$function$;

-- The smart A-Z key of one name: compare with COLLATE "C". Words are '1' + the word; numbers are '0' + their length
-- (4 digits) + the digits without leading zeros, so 2 < 10 and numbers come before words; blank names give '2' (last).
-- jSeries lists the series that are on in this sibling group: a number word, month or roman numeral in a series that
-- is on is read as its number; with '[]' (or NULL) the key is the plain natural order (digits by value, 1st = 1).
CREATE OR REPLACE FUNCTION public.et_smart_sort_key(cName text, jSeries jsonb DEFAULT '[]'::jsonb)
 RETURNS text
 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE
AS $function$
DECLARE
  t text[] := et_smart_tokens(cName);
  n int := cardinality(t);
  g jsonb;
  grp jsonb;
  parts text[] := '{}';
  i int := 1;
  d text;
BEGIN
  IF n = 0 THEN RETURN '2'; END IF;
  IF jSeries IS NOT NULL AND jsonb_typeof(jSeries) = 'array' AND jsonb_array_length(jSeries) > 0 THEN
    g := et_smart_groups(t);
  END IF;
  WHILE i <= n LOOP
    grp := NULL;
    IF g IS NOT NULL THEN
      SELECT x INTO grp FROM jsonb_array_elements(g) AS x
       WHERE (x ->> 's')::int = i AND x ->> 'k' IN ('w', 'm', 'r') AND jSeries ? ((x ->> 'k') || ':' || (x ->> 'p'))
       LIMIT 1;
    END IF;
    IF grp IS NOT NULL THEN
      d := grp ->> 'v';
      i := (grp ->> 'e')::int + 1;
    ELSIF t[i] ~ '^[0-9]+$' THEN
      d := COALESCE(NULLIF(ltrim(t[i], '0'), ''), '0');
      i := i + 1;
    ELSE
      parts := parts || ('1' || t[i]);
      i := i + 1;
      CONTINUE;
    END IF;
    parts := parts || ('0' || lpad(length(d)::text, 4, '0') || d);
  END LOOP;
  RETURN array_to_string(parts, ' ');
END
$function$;

-- The sub-folders of one folder (nParentBundleid NULL = the top of the section) in smart A-Z order: finds the series
-- that are on in this group (number words / months: 2+ siblings after the same text; roman: 2+ siblings, one of them
-- written with 2+ of I, V, X, and no plain single letter after that text), then sorts by key, plain key, exact name,
-- id. nOrder = 1, 2, 3 ...
CREATE OR REPLACE FUNCTION public.et_sibling_smart_order(nSectionid uuid, nParentBundleid uuid)
 RETURNS TABLE ("nBundleid" uuid, "nOrder" int, "cKey" text)
 LANGUAGE sql STABLE PARALLEL SAFE
AS $function$
  WITH sib AS (
    SELECT b."nBundleid" AS id, b."cBundlename"::text AS name
      FROM "BundleMaster" b
     WHERE b."nSectionid" = $1 AND b."nParentBundleid" IS NOT DISTINCT FROM $2),
  cand AS (
    SELECT s.id, c FROM sib s CROSS JOIN LATERAL unnest(et_smart_series(s.name)) AS c),
  cnt AS (
    SELECT c, count(DISTINCT id) AS n FROM cand GROUP BY c),
  act AS (
    SELECT COALESCE(jsonb_agg(x.c), '[]'::jsonb) AS j
      FROM cnt x
     WHERE x.n >= 2
       AND (left(x.c, 2) IN ('w:', 'm:')
            OR (left(x.c, 2) = 'r:'
                AND EXISTS (SELECT 1 FROM cnt r WHERE r.c = 'R:' || substr(x.c, 3))
                AND NOT EXISTS (SELECT 1 FROM cnt l WHERE l.c = 'L:' || substr(x.c, 3)))))
  SELECT s.id,
         (row_number() OVER (ORDER BY k.k COLLATE "C", k.plain COLLATE "C", s.name COLLATE "C" NULLS LAST, s.id))::int,
         k.k
    FROM sib s
   CROSS JOIN act
   CROSS JOIN LATERAL (SELECT et_smart_sort_key(s.name, act.j) AS k, et_smart_sort_key(s.name, '[]'::jsonb) AS plain) AS k
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- B. Sub-folders arranged by hand (PLAN 3.1, 3.3). New tables only; nothing is ever deleted from them.
-- ---------------------------------------------------------------------------------------------------------------------

-- one row per folder whose sub-folders were arranged by hand
CREATE TABLE IF NOT EXISTS public."FolderOrder" (
  "nSectionid"      uuid        NOT NULL,
  "nParentBundleid" uuid        NOT NULL,   -- 00000000-0000-0000-0000-000000000000 = the top of the section
  "jOrder"          jsonb       NOT NULL,   -- sub-folder ids, in order
  "bActive"         boolean     NOT NULL DEFAULT true,  -- false after "Back to A-Z" (the row is kept)
  "nUpdateid"       uuid,
  "dUpdateDt"       timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY ("nSectionid", "nParentBundleid")
);
-- insert-only history: who changed which order, before and after
CREATE TABLE IF NOT EXISTS public."FolderOrderLog" (
  "nLogid"          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  "nSectionid"      uuid        NOT NULL,
  "nParentBundleid" uuid        NOT NULL,
  "jBefore"         jsonb,                  -- the order in force before (NULL = smart A-Z)
  "jAfter"          jsonb,                  -- the order in force after (NULL = smart A-Z)
  "bActiveAfter"    boolean,
  "nUserid"         uuid,
  "dCreateDt"       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS "FolderOrderLog_section_parent_idx" ON public."FolderOrderLog" ("nSectionid", "nParentBundleid", "dCreateDt");

-- The refusal for a Document Store admin call on one section, or NULL when the caller may go on: the ids are there,
-- the caller is a super admin ("UserMaster"."isAdmin") or an active Case Admin of the case, and the section is in the
-- case. (coreapi checks the same, plus the key docs.edit_tab_and_folder_references, before calling.)
CREATE OR REPLACE FUNCTION public.et_admin_section_refusal(nMasterid uuid, nCaseid uuid, nSectionid uuid)
 RETURNS text
 LANGUAGE sql STABLE
AS $function$
  SELECT CASE
    WHEN $1 IS NULL OR $2 IS NULL OR $3 IS NULL THEN 'The case, the section or the user is missing.'
    WHEN NOT (EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = $1 AND um."isAdmin" = true)
           OR EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = $2 AND tr."nUserid" = $1
                        -- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID)
                        AND tr."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid AND tr."cStatus" = 'A'))
      THEN 'Case Admin rights required.'
    WHEN NOT EXISTS (SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = $3 AND s."nCaseid" = $2)
      THEN 'This section is not in this case.'
  END
$function$;

-- The request of the three folder-order calls: {nMasterid, nCaseid, nSectionid, nParentBundleid ('' / null = top)}.
CREATE OR REPLACE FUNCTION public.et_folder_order_request(parameter json,
  OUT nMasterid uuid, OUT nCaseid uuid, OUT nSectionid uuid, OUT nParentid uuid, OUT cRefusal text)
 LANGUAGE plpgsql STABLE
AS $function$
BEGIN
  BEGIN
    nMasterid  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    nParentid  := NULLIF(parameter ->> 'nParentBundleid', '')::uuid;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
    RETURN;
  END;
  cRefusal := et_admin_section_refusal(nMasterid, nCaseid, nSectionid);
  IF cRefusal IS NULL AND nParentid IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM "BundleMaster" m WHERE m."nBundleid" = nParentid AND m."nSectionid" = nSectionid) THEN
    cRefusal := 'The folder is not in this section.';
  END IF;
END
$function$;

-- The sub-folders of one folder in their effective order: the saved order first (ids that are no longer sub-folders
-- of it are skipped), then sub-folders added since, in smart A-Z order (bNew); with no saved order in force, smart
-- A-Z. nSmartOrder = the place in smart A-Z.
CREATE OR REPLACE FUNCTION public.et_folder_effective_order(nSectionid uuid, nParentBundleid uuid)
 RETURNS TABLE ("nBundleid" uuid, "nOrder" int, "nSmartOrder" int, "bNew" boolean)
 LANGUAGE sql STABLE
AS $function$
  WITH sm AS (
    SELECT s."nBundleid" AS id, s."nOrder" AS so FROM et_sibling_smart_order($1, $2) s),
  fo AS (
    SELECT f."jOrder" FROM "FolderOrder" f
     WHERE f."nSectionid" = $1 AND f."nParentBundleid" = COALESCE($2, '00000000-0000-0000-0000-000000000000'::uuid)
       AND f."bActive"),
  saved AS (
    SELECT x.e::uuid AS id, min(x.o) AS o
      FROM fo CROSS JOIN LATERAL jsonb_array_elements_text(fo."jOrder") WITH ORDINALITY AS x(e, o)
     WHERE x.e ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     GROUP BY x.e::uuid)
  SELECT sm.id, (row_number() OVER (ORDER BY sv.o NULLS LAST, sm.so))::int, sm.so,
         (EXISTS (SELECT 1 FROM fo) AND sv.o IS NULL)
    FROM sm LEFT JOIN saved sv ON sv.id = sm.id
$function$;

-- The answer of the three folder-order calls: {bCustom, dUpdateDt, jFolders: [{nBundleid, cBundlename, cBundletag,
-- nOrder, nSmartOrder, bNew}]}.
CREATE OR REPLACE FUNCTION public.et_folder_order_json(nSectionid uuid, nParentBundleid uuid)
 RETURNS jsonb
 LANGUAGE sql STABLE
AS $function$
  SELECT jsonb_build_object(
    'bCustom', f."nSectionid" IS NOT NULL,
    'dUpdateDt', f."dUpdateDt",
    'jFolders', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('nBundleid', e."nBundleid", 'cBundlename', b."cBundlename",
               'cBundletag', b."cBundletag", 'nOrder', e."nOrder", 'nSmartOrder', e."nSmartOrder", 'bNew', e."bNew")
               ORDER BY e."nOrder")
        FROM et_folder_effective_order($1, $2) e JOIN "BundleMaster" b ON b."nBundleid" = e."nBundleid"), '[]'::jsonb))
    FROM (SELECT 1) AS one
    LEFT JOIN "FolderOrder" f ON f."nSectionid" = $1
     AND f."nParentBundleid" = COALESCE($2, '00000000-0000-0000-0000-000000000000'::uuid) AND f."bActive"
$function$;

-- coreapi GET bundles-creations/folderorder: the sub-folders of one folder in effective order.
-- {nMasterid, nCaseid, nSectionid, nParentBundleid} -> msg 1, bCustom, dUpdateDt, nChanged 0, jFolders; or msg -1, value.
CREATE OR REPLACE FUNCTION public.et_admin_folder_order_get(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  q record;
  j jsonb;
BEGIN
  q := et_folder_order_request(parameter);
  IF q.cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, q.cRefusal AS value;
    RETURN ref;
  END IF;
  j := et_folder_order_json(q.nSectionid, q.nParentid);
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, (j ->> 'bCustom')::boolean AS "bCustom",
                      (j ->> 'dUpdateDt')::timestamptz AS "dUpdateDt", 0 AS "nChanged", j -> 'jFolders' AS "jFolders";
  RETURN ref;
END
$function$;

-- coreapi POST bundles-creations/folderorder: save the order of the sub-folders of one folder.
-- {..., jOrder: [nBundleid, ...]} (array or JSON text): exactly the current sub-folders, each once. Saving the order in
-- force again changes nothing. Logged in "FolderOrderLog".
CREATE OR REPLACE FUNCTION public.et_admin_folder_order_save(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  maxItems constant int := 10000;
  q record;
  cRefusal text;
  jIn jsonb; aIds uuid[]; jNew jsonb;
  nKids int;
  pkey uuid;
  old record; hadOld boolean;
  nChanged int := 0;
  j jsonb;
BEGIN
  q := et_folder_order_request(parameter);
  cRefusal := q.cRefusal;
  IF cRefusal IS NULL THEN
    BEGIN
      jIn := CASE WHEN json_typeof(parameter -> 'jOrder') = 'string' THEN (parameter ->> 'jOrder')::jsonb
                  ELSE (parameter -> 'jOrder')::jsonb END;
      IF jIn IS NULL OR jsonb_typeof(jIn) <> 'array' THEN
        cRefusal := 'The order list is not valid.';
      ELSE
        aIds := ARRAY(SELECT e.x::uuid FROM jsonb_array_elements_text(jIn) WITH ORDINALITY AS e(x, o) ORDER BY e.o);
        IF EXISTS (SELECT 1 FROM unnest(aIds) AS x WHERE x IS NULL) THEN
          cRefusal := 'The order list is not valid.';
        END IF;
      END IF;
    EXCEPTION WHEN others THEN
      cRefusal := 'The order list is not valid.';
    END;
  END IF;
  IF cRefusal IS NULL AND cardinality(aIds) > maxItems THEN
    cRefusal := format('Send at most %s folders at a time.', maxItems);
  END IF;

  IF cRefusal IS NULL THEN
    pkey := COALESCE(q.nParentid, '00000000-0000-0000-0000-000000000000'::uuid);
    -- one save of one folder's order at a time
    PERFORM pg_advisory_xact_lock(hashtextextended('et_folder_order:' || q.nSectionid::text || ':' || pkey::text, 0));
    SELECT count(*) INTO nKids FROM "BundleMaster" m
     WHERE m."nSectionid" = q.nSectionid AND m."nParentBundleid" IS NOT DISTINCT FROM q.nParentid;
    IF nKids = 0 THEN
      cRefusal := 'There are no sub-folders to arrange.';
    ELSIF cardinality(aIds) <> (SELECT count(DISTINCT x) FROM unnest(aIds) AS x) THEN
      cRefusal := 'A folder is listed more than once.';
    ELSIF cardinality(aIds) <> nKids OR EXISTS (
            SELECT 1 FROM unnest(aIds) AS x WHERE NOT EXISTS (
              SELECT 1 FROM "BundleMaster" m WHERE m."nBundleid" = x AND m."nSectionid" = q.nSectionid
                 AND m."nParentBundleid" IS NOT DISTINCT FROM q.nParentid)) THEN
      cRefusal := 'The sub-folders have changed since the list was opened. Reload and try again.';
    END IF;
  END IF;

  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  jNew := to_jsonb(ARRAY(SELECT x::text FROM unnest(aIds) WITH ORDINALITY AS u(x, o) ORDER BY u.o));
  SELECT f."jOrder", f."bActive" INTO old FROM "FolderOrder" f
   WHERE f."nSectionid" = q.nSectionid AND f."nParentBundleid" = pkey FOR UPDATE;
  hadOld := FOUND;
  IF NOT (hadOld AND old."bActive" AND old."jOrder" = jNew) THEN
    INSERT INTO "FolderOrder" ("nSectionid", "nParentBundleid", "jOrder", "bActive", "nUpdateid", "dUpdateDt")
    VALUES (q.nSectionid, pkey, jNew, true, q.nMasterid, now())
    ON CONFLICT ("nSectionid", "nParentBundleid") DO UPDATE
      SET "jOrder" = EXCLUDED."jOrder", "bActive" = true, "nUpdateid" = EXCLUDED."nUpdateid", "dUpdateDt" = now();
    INSERT INTO "FolderOrderLog" ("nSectionid", "nParentBundleid", "jBefore", "jAfter", "bActiveAfter", "nUserid")
    VALUES (q.nSectionid, pkey, CASE WHEN hadOld AND old."bActive" THEN old."jOrder" END, jNew, true, q.nMasterid);
    nChanged := 1;
  END IF;

  j := et_folder_order_json(q.nSectionid, q.nParentid);
  OPEN ref FOR SELECT 1 AS msg, 'Saved' AS value, (j ->> 'bCustom')::boolean AS "bCustom",
                      (j ->> 'dUpdateDt')::timestamptz AS "dUpdateDt", nChanged AS "nChanged", j -> 'jFolders' AS "jFolders";
  RETURN ref;
END
$function$;

-- coreapi POST bundles-creations/folderorder/reset: "Back to A-Z" for one folder. The saved order is kept with
-- bActive = false (nothing is deleted) and the change is logged.
CREATE OR REPLACE FUNCTION public.et_admin_folder_order_reset(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  q record;
  pkey uuid;
  old record;
  nChanged int := 0;
  j jsonb;
BEGIN
  q := et_folder_order_request(parameter);
  IF q.cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, q.cRefusal AS value;
    RETURN ref;
  END IF;
  pkey := COALESCE(q.nParentid, '00000000-0000-0000-0000-000000000000'::uuid);
  PERFORM pg_advisory_xact_lock(hashtextextended('et_folder_order:' || q.nSectionid::text || ':' || pkey::text, 0));
  SELECT f."jOrder", f."bActive" INTO old FROM "FolderOrder" f
   WHERE f."nSectionid" = q.nSectionid AND f."nParentBundleid" = pkey FOR UPDATE;
  IF FOUND AND old."bActive" THEN
    UPDATE "FolderOrder" SET "bActive" = false, "nUpdateid" = q.nMasterid, "dUpdateDt" = now()
     WHERE "nSectionid" = q.nSectionid AND "nParentBundleid" = pkey;
    INSERT INTO "FolderOrderLog" ("nSectionid", "nParentBundleid", "jBefore", "jAfter", "bActiveAfter", "nUserid")
    VALUES (q.nSectionid, pkey, old."jOrder", NULL, false, q.nMasterid);
    nChanged := 1;
  END IF;
  j := et_folder_order_json(q.nSectionid, q.nParentid);
  OPEN ref FOR SELECT 1 AS msg, 'Back to A-Z' AS value, (j ->> 'bCustom')::boolean AS "bCustom",
                      (j ->> 'dUpdateDt')::timestamptz AS "dUpdateDt", nChanged AS "nChanged", j -> 'jFolders' AS "jFolders";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- C. "Number tabs below this folder" (PLAN 3.2): preview, apply, undo.
-- ---------------------------------------------------------------------------------------------------------------------

-- One row per applied run: the exact old and new value of every file tab and folder reference it changed, so the run
-- can be undone without reading "BatchlogDetail" (3.5 million rows, no index on "nBlogid"). Never deleted.
CREATE TABLE IF NOT EXISTS public."AutotabRun" (
  "nRunid"      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid"     uuid        NOT NULL,
  "nSectionid"  uuid        NOT NULL,
  "nBundleid"   uuid        NOT NULL,   -- the folder numbered from
  "nBlogid"     uuid,                   -- its "Batchlog" row
  "jOptions"    jsonb       NOT NULL,
  "jFiles"      jsonb       NOT NULL,   -- [{i: nBundledetailid, o: old cTab, n: new cTab}]
  "jFolders"    jsonb       NOT NULL,   -- [{i: nBundleid, o: old cBundletag, n: new cBundletag}]
  "nUserid"     uuid,
  "dCreateDt"   timestamptz NOT NULL DEFAULT now(),
  "nUndoBlogid" uuid,
  "nUndoUserid" uuid,
  "dUndoDt"     timestamptz
);
CREATE INDEX IF NOT EXISTS "AutotabRun_case_idx" ON public."AutotabRun" ("nCaseid", "dCreateDt");

-- The numbering of every file and folder below one folder (read only). The walk is depth first: a folder's own live
-- files in plain natural name order, then its sub-folders in their effective order (et_folder_effective_order), or
-- the files after the sub-folders. One counter for the whole walk: cStart + cSep + 1, 2, 3 ... whatever the depth.
--   bCoverSelf:  the start folder's first own file gets cStart itself (and no number).
--   bBlankOnly:  only files without a tab are numbered, after the highest cStart+cSep+n already used below; folder
--                references are only filled where blank.
--   bFolderRefs: the start folder gets cStart; a folder with own files gets its first own file's tab; a folder with
--                only sub-folders gets the range "<first tab>-<last number>" (or the first tab when it holds one file);
--                a folder with no file below keeps its reference (bEmpty).
CREATE OR REPLACE FUNCTION public.et_autotab_plan(nSectionid uuid, nRootid uuid, cStart text, cSep text,
  bCoverSelf boolean, bFilesAfter boolean, bBlankOnly boolean, bFolderRefs boolean)
 RETURNS TABLE ("cKind" text, "nId" uuid, "nParentid" uuid, "nWalk" int, "nDepth" int, "cName" text, "cOld" text,
                "cNew" text, "bEmpty" boolean)
 LANGUAGE sql STABLE
AS $function$
  WITH RECURSIVE w AS (
    SELECT m."nBundleid" AS id, NULL::uuid AS par, 0 AS depth, ARRAY[]::int[] AS path, ARRAY[m."nBundleid"] AS anc,
           m."cBundlename"::text AS name, m."cBundletag"::text AS tag
      FROM "BundleMaster" m
     WHERE m."nBundleid" = $2 AND m."nSectionid" = $1
    UNION ALL
    SELECT c."nBundleid", w.id, w.depth + 1, w.path || e."nOrder", w.anc || c."nBundleid",
           c."cBundlename"::text, c."cBundletag"::text
      FROM w
     CROSS JOIN LATERAL et_folder_effective_order($1, w.id) AS e
      JOIN "BundleMaster" c ON c."nBundleid" = e."nBundleid"
     WHERE w.depth < 100 AND c."nBundleid" <> ALL (w.anc)),
  f0 AS (
    SELECT d."nBundledetailid" AS id, d."nBundleid" AS fid, d."cFilename"::text AS name, d."cTab"::text AS tab,
           NULLIF(btrim(d."cTab"), '') AS tabt, w.depth + 1 AS depth, w.anc, w.path AS fpath, (w.depth = 0) AS atroot,
           (row_number() OVER (PARTITION BY d."nBundleid"
              ORDER BY et_smart_sort_key(d."cFilename", '[]'::jsonb) COLLATE "C", d."cFilename" COLLATE "C",
                       d."nBundledetailid"))::int AS rn
      FROM "BundleDetail" d
      JOIN w ON w.id = d."nBundleid"
     WHERE d."nSectionid" = $1 AND d."cStatus" = 'C'),
  f1 AS (
    SELECT f0.*, (row_number() OVER (ORDER BY f0.fpath || CASE WHEN $6 THEN 2147483647 ELSE 0 END || f0.rn))::int AS walk
      FROM f0),
  -- only blanks: the highest number already used (cStart + cSep + digits)
  mx AS (
    SELECT COALESCE(max(substr(f1.tabt, length($3 || $4) + 1)::numeric), 0) AS n
      FROM f1
     WHERE $7 AND lower(left(f1.tabt, length($3 || $4))) = lower($3 || $4)
       AND substr(f1.tabt, length($3 || $4) + 1) ~ '^[0-9]{1,15}$'),
  -- the cover gets cStart (only blanks: if no file below has it yet)
  cv AS (
    SELECT $5 AND NOT ($7 AND EXISTS (SELECT 1 FROM f1 WHERE lower(f1.tabt) = lower($3))) AS ok),
  f2 AS (
    SELECT f1.*, (NOT $7 OR f1.tabt IS NULL) AS renum,
           (f1.atroot AND f1.rn = 1 AND cv.ok AND (NOT $7 OR f1.tabt IS NULL)) AS takes
      FROM f1 CROSS JOIN cv),
  f3 AS (
    SELECT f2.*,
           CASE WHEN f2.takes THEN $3
                WHEN f2.renum THEN $3 || $4
                     || (mx.n + row_number() OVER (PARTITION BY (f2.renum AND NOT f2.takes) ORDER BY f2.walk))::text
                ELSE f2.tabt END AS new   -- a kept tab, trimmed: spaces round it are not a change
      FROM f2 CROSS JOIN mx),
  fb AS (   -- the files below each folder: first and last in the walk
    SELECT a.fid AS folder, min(f3.walk) AS wmin, max(f3.walk) AS wmax
      FROM f3 CROSS JOIN LATERAL unnest(f3.anc) AS a(fid)
     GROUP BY a.fid),
  own AS (
    SELECT f3.fid AS folder, f3.new AS firsttab FROM f3 WHERE f3.rn = 1),
  fr AS (
    SELECT w.*, fb.folder IS NULL AS empty,
           CASE   -- a kept reference is trimmed, as a kept tab: spaces round it are not a change
             WHEN NOT $8 THEN NULLIF(btrim(w.tag), '')
             WHEN $7 AND NULLIF(btrim(w.tag), '') IS NOT NULL THEN btrim(w.tag)
             WHEN w.depth = 0 THEN $3
             WHEN own.folder IS NOT NULL THEN own.firsttab
             WHEN fb.folder IS NULL THEN NULLIF(btrim(w.tag), '')
             WHEN fb.wmin = fb.wmax THEN lo.new
             WHEN lower(left(hi.new, length($3 || $4))) = lower($3 || $4)
                  AND substr(hi.new, length($3 || $4) + 1) ~ '^[0-9]+$'
               THEN lo.new || '-' || substr(hi.new, length($3 || $4) + 1)
             ELSE lo.new
           END AS new
      FROM w
      LEFT JOIN own ON own.folder = w.id
      LEFT JOIN fb ON fb.folder = w.id
      LEFT JOIN f3 lo ON lo.walk = fb.wmin
      LEFT JOIN f3 hi ON hi.walk = fb.wmax)
  SELECT 'folder', fr.id, fr.par, (row_number() OVER (ORDER BY fr.path))::int, fr.depth, fr.name, fr.tag, fr.new, fr.empty
    FROM fr
  UNION ALL
  SELECT 'file', f3.id, f3.fid, f3.walk, f3.depth, f3.name, f3.tab, f3.new, false
    FROM f3
$function$;

-- The request of preview and apply: {nMasterid, nCaseid, nSectionid, nBundleid (the folder), cStart?, cSeparator
-- ('auto' | 'dot' | 'none'), cCover ('self' | 'one'), cFiles ('before' | 'after'), cScope ('all' | 'blank'),
-- bFolderRefs (true)}; the defaults are the first values. Refuses a run of no file or of more than 25,000 files.
CREATE OR REPLACE FUNCTION public.et_autotab_request(parameter json,
  OUT nMasterid uuid, OUT nCaseid uuid, OUT nSectionid uuid, OUT nRootid uuid, OUT cStart text, OUT cSep text,
  OUT bCoverSelf boolean, OUT bFilesAfter boolean, OUT bBlankOnly boolean, OUT bFolderRefs boolean,
  OUT jOptions jsonb, OUT cRefusal text)
 LANGUAGE plpgsql STABLE
AS $function$
DECLARE
  maxFiles constant int := 25000;
  cSepOpt text; cCover text; cFiles text; cScope text; jRefs json; cRootTag text; nFiles bigint;
BEGIN
  BEGIN
    nMasterid  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    nRootid    := NULLIF(parameter ->> 'nBundleid', '')::uuid;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
    RETURN;
  END;
  cRefusal := et_admin_section_refusal(nMasterid, nCaseid, nSectionid);
  IF cRefusal IS NOT NULL THEN RETURN; END IF;
  IF nRootid IS NULL THEN
    cRefusal := 'Choose the folder to number.';
    RETURN;
  END IF;
  SELECT m."cBundletag" INTO cRootTag FROM "BundleMaster" m WHERE m."nBundleid" = nRootid AND m."nSectionid" = nSectionid;
  IF NOT FOUND THEN
    cRefusal := 'The folder is not in this section.';
    RETURN;
  END IF;

  cSepOpt := COALESCE(NULLIF(parameter ->> 'cSeparator', ''), 'auto');
  cCover  := COALESCE(NULLIF(parameter ->> 'cCover', ''), 'self');
  cFiles  := COALESCE(NULLIF(parameter ->> 'cFiles', ''), 'before');
  cScope  := COALESCE(NULLIF(parameter ->> 'cScope', ''), 'all');
  jRefs   := parameter -> 'bFolderRefs';
  IF cSepOpt NOT IN ('auto', 'dot', 'none') OR cCover NOT IN ('self', 'one') OR cFiles NOT IN ('before', 'after')
     OR cScope NOT IN ('all', 'blank')
     OR (jRefs IS NOT NULL AND json_typeof(jRefs) <> 'null' AND NOT (json_typeof(jRefs) = 'boolean'
         OR (json_typeof(jRefs) = 'string' AND (jRefs #>> '{}') IN ('true', 'false')))) THEN
    cRefusal := 'An option is not valid.';
    RETURN;
  END IF;
  bCoverSelf  := cCover = 'self';
  bFilesAfter := cFiles = 'after';
  bBlankOnly  := cScope = 'blank';
  bFolderRefs := COALESCE((jRefs #>> '{}')::boolean, true);

  cStart := COALESCE(NULLIF(btrim(parameter ->> 'cStart'), ''), NULLIF(btrim(cRootTag), ''));
  IF cStart IS NULL THEN
    cRefusal := 'Give the reference to start from.';
    RETURN;
  END IF;
  IF length(cStart) > 50 THEN
    cRefusal := 'The start reference can have at most 50 characters.';
    RETURN;
  END IF;
  cSep := CASE cSepOpt WHEN 'dot' THEN '.' WHEN 'none' THEN ''
                       ELSE CASE WHEN cStart ~ '[0-9]$' THEN '.' ELSE '' END END;

  -- the live files below the folder (UNION: a loop in the folder tree cannot repeat)
  WITH RECURSIVE t(id) AS (
    SELECT nRootid
    UNION
    SELECT m."nBundleid" FROM "BundleMaster" m JOIN t ON m."nParentBundleid" = t.id WHERE m."nSectionid" = nSectionid)
  SELECT count(*) INTO nFiles
    FROM "BundleDetail" d
   WHERE d."nSectionid" = nSectionid AND d."cStatus" = 'C' AND d."nBundleid" IN (SELECT id FROM t);
  IF nFiles = 0 THEN
    cRefusal := 'There are no files below this folder.';
    RETURN;
  END IF;
  IF nFiles > maxFiles THEN
    cRefusal := format('There are %s files below this folder; number at most %s at a time.', nFiles, maxFiles);
    RETURN;
  END IF;
  jOptions := jsonb_build_object('cStart', cStart, 'cSeparator', cSepOpt, 'cCover', cCover, 'cFiles', cFiles,
                                 'cScope', cScope, 'bFolderRefs', bFolderRefs);
END
$function$;

-- Fills the session's temp tables _at_plan (the numbering, bChanged = the value really changes) and _at_clash (new
-- tabs that another live file already has, or will have) and returns the counts and the fingerprint. Clashes are
-- looked for in every section of the case, because a tab opens the first file of the case that has it
-- (et_get_filedata); another case never counts. The temp tables are this transaction's own (ON COMMIT DROP).
CREATE OR REPLACE FUNCTION public.et_autotab_build(q record)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
DECLARE
  s jsonb;
BEGIN
  IF to_regclass('pg_temp._at_plan') IS NULL THEN
    CREATE TEMP TABLE _at_plan ("cKind" text, "nId" uuid, "nParentid" uuid, "nWalk" int, "nDepth" int, "cName" text,
      "cOld" text, "cNew" text, "bEmpty" boolean, "bChanged" boolean) ON COMMIT DROP;
    CREATE TEMP TABLE _at_clash ("nId" uuid, "cNew" text, "nOtherid" uuid, "cOtherName" text, "bOutside" boolean) ON COMMIT DROP;
  ELSE
    TRUNCATE _at_plan, _at_clash;
  END IF;

  INSERT INTO _at_plan
  SELECT p.*, NULLIF(btrim(p."cOld"), '') IS DISTINCT FROM p."cNew"
    FROM et_autotab_plan(q.nSectionid, q.nRootid, q.cStart, q.cSep, q.bCoverSelf, q.bFilesAfter, q.bBlankOnly,
                         q.bFolderRefs) AS p;
  ANALYZE _at_plan;

  INSERT INTO _at_clash
  SELECT p."nId", p."cNew", o.id, o.name, o.outside
    FROM _at_plan p
    JOIN (SELECT d."nBundledetailid" AS id, d."cFilename"::text AS name, lower(btrim(d."cTab")) AS t, true AS outside
            FROM "BundleDetail" d
           WHERE d."nSectionid" IN (SELECT sm."nSectionid" FROM "SectionMaster" sm WHERE sm."nCaseid" = q.nCaseid)
             AND d."cStatus" = 'C' AND NULLIF(btrim(d."cTab"), '') IS NOT NULL
             AND NOT EXISTS (SELECT 1 FROM _at_plan x WHERE x."cKind" = 'file' AND x."nId" = d."nBundledetailid")
          UNION ALL
          SELECT x."nId", x."cName", lower(btrim(x."cNew")), false
            FROM _at_plan x
           WHERE x."cKind" = 'file' AND NULLIF(btrim(x."cNew"), '') IS NOT NULL) AS o
      ON o.t = lower(btrim(p."cNew")) AND o.id <> p."nId"
   WHERE p."cKind" = 'file' AND p."bChanged";

  SELECT jsonb_build_object(
           'nFiles', count(*) FILTER (WHERE p."cKind" = 'file'),
           'nFilesChanged', count(*) FILTER (WHERE p."cKind" = 'file' AND p."bChanged"),
           'nFilesRetabbed', count(*) FILTER (WHERE p."cKind" = 'file' AND p."bChanged" AND NULLIF(btrim(p."cOld"), '') IS NOT NULL),
           'nFolders', count(*) FILTER (WHERE p."cKind" = 'folder'),
           'nFoldersChanged', count(*) FILTER (WHERE p."cKind" = 'folder' AND p."bChanged"),
           'nEmptyFolders', count(*) FILTER (WHERE p."cKind" = 'folder' AND p."bEmpty"),
           'bTooLong', COALESCE(bool_or(length(p."cNew") > 50), false),
           'nClashes', (SELECT count(DISTINCT c."nId") FROM _at_clash c),
           'cFingerprint', md5(q.jOptions::text || '#' || COALESCE(string_agg(
               p."cKind" || ':' || p."nId"::text || ':' || COALESCE(p."cOld", chr(1)) || '>' || COALESCE(p."cNew", chr(1)),
               '|' ORDER BY p."cKind", p."nWalk"), '')))
    INTO s
    FROM _at_plan p;
  RETURN s;
END
$function$;

-- coreapi POST bundles-creations/autotab/preview: the numbering, nothing saved.
-- -> msg 1, cStart, cSeparator, counts, aEmptyFolders, nClashes, jClashes (first 200), jFolders, jFiles, cFingerprint;
--    or msg -1, value.
CREATE OR REPLACE FUNCTION public.et_admin_autotab_preview(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  q record;
  s jsonb;
BEGIN
  q := et_autotab_request(parameter);
  IF q.cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, q.cRefusal AS value;
    RETURN ref;
  END IF;
  s := et_autotab_build(q);
  IF (s ->> 'bTooLong')::boolean THEN
    OPEN ref FOR SELECT -1 AS msg, 'A new tab or folder reference would be longer than 50 characters.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
  SELECT 1 AS msg, 'OK' AS value, q.cStart AS "cStart", q.cSep AS "cSeparator",
         (s ->> 'nFiles')::int AS "nFiles", (s ->> 'nFilesChanged')::int AS "nFilesChanged",
         (s ->> 'nFilesRetabbed')::int AS "nFilesRetabbed", (s ->> 'nFolders')::int AS "nFolders",
         (s ->> 'nFoldersChanged')::int AS "nFoldersChanged", (s ->> 'nEmptyFolders')::int AS "nEmptyFolders",
         (SELECT COALESCE(jsonb_agg(p."nId" ORDER BY p."nWalk"), '[]') FROM _at_plan p WHERE p."cKind" = 'folder' AND p."bEmpty") AS "aEmptyFolders",
         (s ->> 'nClashes')::int AS "nClashes",
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundledetailid', c."nId", 'cTab', c."cNew", 'nOtherid', c."nOtherid",
                   'cOtherFilename', c."cOtherName", 'bOutside', c."bOutside")), '[]')
            FROM (SELECT * FROM _at_clash ORDER BY "cNew", "nId", "nOtherid" LIMIT 200) c) AS "jClashes",
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundleid', p."nId", 'nParentBundleid', p."nParentid", 'nWalk', p."nWalk",
                   'nDepth', p."nDepth", 'cBundlename', p."cName", 'cOld', p."cOld", 'cNew', p."cNew", 'bEmpty', p."bEmpty",
                   'bChanged', p."bChanged") ORDER BY p."nWalk"), '[]')
            FROM _at_plan p WHERE p."cKind" = 'folder') AS "jFolders",
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundledetailid', p."nId", 'nBundleid', p."nParentid", 'nWalk', p."nWalk",
                   'nDepth', p."nDepth", 'cFilename', p."cName", 'cOld', p."cOld", 'cNew', p."cNew", 'bChanged', p."bChanged")
                   ORDER BY p."nWalk"), '[]')
            FROM _at_plan p WHERE p."cKind" = 'file') AS "jFiles",
         s ->> 'cFingerprint' AS "cFingerprint";
  RETURN ref;
END
$function$;

-- coreapi POST bundles-creations/autotab/apply: {the preview's request + cFingerprint (+ cSource)}. Computes the
-- numbering again; saves only if it is still exactly the one previewed, no new tab clashes and nothing is too long.
-- All in the caller's one transaction; logged in "Batchlog"/"BatchlogDetail" (12-07 "Edit columns" format) and kept
-- in "AutotabRun" for undo. -> msg 1, nRunid, nBlogid, nFilesChanged, nFoldersChanged; or msg -1, value.
CREATE OR REPLACE FUNCTION public.et_admin_autotab_apply(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  q record;
  s jsonb;
  cFp text;
  cSource text;
  nStale int;
  nFiles int; nFolders int;
  nBlogid uuid; nRunid uuid;
  aFolders uuid[];
BEGIN
  q := et_autotab_request(parameter);
  IF q.cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, q.cRefusal AS value;
    RETURN ref;
  END IF;
  cFp := NULLIF(btrim(parameter ->> 'cFingerprint'), '');
  IF cFp IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Preview first.' AS value;
    RETURN ref;
  END IF;
  cSource := NULLIF(btrim(parameter ->> 'cSource'), '');

  -- One numbering run (or undo) per CASE at a time: new tabs are checked against every section of the case.
  PERFORM pg_advisory_xact_lock(hashtextextended('et_autotab:' || q.nCaseid::text, 0));
  -- Hold every folder and live file below the folder until the transaction ends, BEFORE the numbering is computed, so
  -- nothing below can be renamed, moved, re-tabbed or deleted between the check and the save. Rows are locked in id
  -- order (folders, then files), as undo does, so two callers never wait on each other in a circle.
  aFolders := ARRAY(
    WITH RECURSIVE t(id) AS (
      SELECT q.nRootid
      UNION
      SELECT m."nBundleid" FROM "BundleMaster" m JOIN t ON m."nParentBundleid" = t.id WHERE m."nSectionid" = q.nSectionid)
    SELECT id FROM t);
  PERFORM 1 FROM "BundleMaster" m
   WHERE m."nBundleid" IN (SELECT unnest(aFolders)) ORDER BY m."nBundleid" FOR UPDATE;
  PERFORM 1 FROM "BundleDetail" d
   WHERE d."nSectionid" = q.nSectionid AND d."cStatus" = 'C' AND d."nBundleid" IN (SELECT unnest(aFolders))
   ORDER BY d."nBundledetailid" FOR UPDATE;
  s := et_autotab_build(q);
  IF (s ->> 'bTooLong')::boolean THEN
    OPEN ref FOR SELECT -1 AS msg, 'A new tab or folder reference would be longer than 50 characters.' AS value;
    RETURN ref;
  END IF;
  IF s ->> 'cFingerprint' <> cFp THEN
    OPEN ref FOR SELECT -1 AS msg, 'The files or folders changed since the preview. Preview again; nothing was saved.' AS value;
    RETURN ref;
  END IF;
  IF (s ->> 'nClashes')::int > 0 THEN
    OPEN ref FOR SELECT -1 AS msg,
      format('%s new tab(s) are already used by other files in this case. Nothing was saved.', s ->> 'nClashes') AS value;
    RETURN ref;
  END IF;

  -- defence in depth: every value to change is still the one the numbering read (the rows are held since before)
  SELECT count(*) INTO nStale FROM _at_plan p
   WHERE p."bChanged" AND NOT CASE p."cKind"
     WHEN 'file' THEN EXISTS (SELECT 1 FROM "BundleDetail" b WHERE b."nBundledetailid" = p."nId" AND b."nSectionid" = q.nSectionid
                                AND b."cStatus" = 'C' AND b."cTab" IS NOT DISTINCT FROM p."cOld")
     ELSE EXISTS (SELECT 1 FROM "BundleMaster" m WHERE m."nBundleid" = p."nId" AND m."nSectionid" = q.nSectionid
                    AND m."cBundletag" IS NOT DISTINCT FROM p."cOld") END;
  IF nStale > 0 THEN
    OPEN ref FOR SELECT -1 AS msg, 'The files or folders changed since the preview. Preview again; nothing was saved.' AS value;
    RETURN ref;
  END IF;

  nFiles := (s ->> 'nFilesChanged')::int;
  nFolders := (s ->> 'nFoldersChanged')::int;
  IF nFiles + nFolders = 0 THEN
    OPEN ref FOR SELECT 1 AS msg, 'Nothing to change.' AS value, NULL::uuid AS "nRunid", NULL::uuid AS "nBlogid",
                        0 AS "nFilesChanged", 0 AS "nFoldersChanged";
    RETURN ref;
  END IF;

  -- the log first (12-07 "Edit columns" format): one Batchlog row; a Tab row per file; a folder reference change is
  -- logged once per live file of that folder (a folder with no file of its own is listed in cBundleids)
  INSERT INTO "Batchlog" ("nCaseid", "nSectionid", "cFilename", "cBundleids", "cColumn", "nCreateId", "cStatus", "dUpdateDt")
  VALUES (q.nCaseid, q.nSectionid, COALESCE(cSource, 'Number tabs'),
          (SELECT array_agg(DISTINCT x) FROM (
             SELECT p."nParentid" AS x FROM _at_plan p WHERE p."cKind" = 'file' AND p."bChanged" AND p."nParentid" IS NOT NULL
             UNION SELECT p."nId" FROM _at_plan p WHERE p."cKind" = 'folder' AND p."bChanged") AS f),
          '["Bundle","cBundletag"],["Tab","cTab"]', q.nMasterid, 'C', now())
  RETURNING "Batchlog"."nBlogid" INTO nBlogid;
  INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
  SELECT nBlogid, p."nId", 'Tab', p."cOld", p."cNew", true FROM _at_plan p WHERE p."cKind" = 'file' AND p."bChanged";
  INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
  SELECT nBlogid, b."nBundledetailid", 'Bundle', p."cOld", p."cNew", true
    FROM _at_plan p
    JOIN "BundleDetail" b ON b."nBundleid" = p."nId" AND b."nSectionid" = q.nSectionid AND b."cStatus" = 'C'
   WHERE p."cKind" = 'folder' AND p."bChanged";

  UPDATE "BundleDetail" b SET "cTab" = p."cNew", "dUpdateDt" = now(), "nUpdateId" = q.nMasterid
    FROM _at_plan p WHERE p."cKind" = 'file' AND p."bChanged" AND b."nBundledetailid" = p."nId";
  UPDATE "BundleMaster" m SET "cBundletag" = p."cNew", "dUpdateDt" = now(), "nUpdateId" = q.nMasterid
    FROM _at_plan p WHERE p."cKind" = 'folder' AND p."bChanged" AND m."nBundleid" = p."nId";

  INSERT INTO "AutotabRun" ("nCaseid", "nSectionid", "nBundleid", "nBlogid", "jOptions", "jFiles", "jFolders", "nUserid")
  VALUES (q.nCaseid, q.nSectionid, q.nRootid, nBlogid, q.jOptions,
          -- per changed file: i id, o old tab, n new tab, d the other live files of the case that already had the old
          -- tab (an old duplicate: undo may put it back as it was; a file that takes the tab later blocks the undo)
          (WITH ch AS (
             SELECT p."nId", lower(btrim(p."cOld")) AS t FROM _at_plan p
              WHERE p."cKind" = 'file' AND p."bChanged" AND NULLIF(btrim(p."cOld"), '') IS NOT NULL),
           dup AS (
             SELECT ch."nId", jsonb_agg(o."nBundledetailid" ORDER BY o."nBundledetailid") AS ids
               FROM ch
               JOIN "BundleDetail" o ON lower(btrim(o."cTab")) = ch.t
              WHERE o."nSectionid" IN (SELECT sm."nSectionid" FROM "SectionMaster" sm WHERE sm."nCaseid" = q.nCaseid)
                AND o."cStatus" = 'C'
                AND NOT EXISTS (SELECT 1 FROM _at_plan x WHERE x."cKind" = 'file' AND x."bChanged" AND x."nId" = o."nBundledetailid")
              GROUP BY ch."nId")
           SELECT COALESCE(jsonb_agg(jsonb_build_object('i', p."nId", 'o', p."cOld", 'n', p."cNew")
                                     || CASE WHEN dup.ids IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('d', dup.ids) END
                                     ORDER BY p."nWalk"), '[]')
             FROM _at_plan p LEFT JOIN dup ON dup."nId" = p."nId"
            WHERE p."cKind" = 'file' AND p."bChanged"),
          (SELECT COALESCE(jsonb_agg(jsonb_build_object('i', p."nId", 'o', p."cOld", 'n', p."cNew") ORDER BY p."nWalk"), '[]')
             FROM _at_plan p WHERE p."cKind" = 'folder' AND p."bChanged"),
          q.nMasterid)
  RETURNING "AutotabRun"."nRunid" INTO nRunid;

  OPEN ref FOR SELECT 1 AS msg, 'Saved' AS value, nRunid AS "nRunid", nBlogid AS "nBlogid",
                      nFiles AS "nFilesChanged", nFolders AS "nFoldersChanged";
  RETURN ref;
END
$function$;

-- coreapi POST bundles-creations/autotab/undo: {nMasterid, nCaseid, nRunid}. Puts back the old value of everything
-- one run changed, only if none of it was changed since (all or nothing); a file no longer live, or a folder no longer
-- in the section, is skipped. Logged like the run; the run is marked undone (once).
-- -> msg 1, nFilesRestored, nFoldersRestored, nSkipped, nBlogid; or msg -1, value.
CREATE OR REPLACE FUNCTION public.et_admin_autotab_undo(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  nMasterid uuid; nCaseid uuid; nRunid uuid;
  run record;
  nConflicts int; nSkipped int; nFiles int; nFolders int;
  nClashes int; jClashes jsonb;
  nBlogid uuid;
BEGIN
  BEGIN
    nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nRunid    := NULLIF(parameter ->> 'nRunid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  IF nMasterid IS NULL OR nCaseid IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'The case, the section or the user is missing.' AS value;
    RETURN ref;
  END IF;
  IF NOT (EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true)
       OR EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = nMasterid
                    AND tr."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid AND tr."cStatus" = 'A')) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Case Admin rights required.' AS value;
    RETURN ref;
  END IF;
  IF nRunid IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Choose the run to undo.' AS value;
    RETURN ref;
  END IF;
  SELECT * INTO run FROM "AutotabRun" r WHERE r."nRunid" = nRunid FOR UPDATE;
  IF NOT FOUND OR run."nCaseid" <> nCaseid THEN
    OPEN ref FOR SELECT -1 AS msg, 'This run is not in this case.' AS value;
    RETURN ref;
  END IF;
  IF run."dUndoDt" IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'This run was already undone.' AS value;
    RETURN ref;
  END IF;
  -- the same lock as apply: one numbering run or undo per case at a time
  PERFORM pg_advisory_xact_lock(hashtextextended('et_autotab:' || run."nCaseid"::text, 0));

  IF to_regclass('pg_temp._at_undo') IS NULL THEN
    CREATE TEMP TABLE _at_undo ("cKind" text, "nId" uuid, "cOld" text, "cNew" text, "bLive" boolean, "bConflict" boolean) ON COMMIT DROP;
  ELSE
    TRUNCATE _at_undo;
  END IF;
  -- hold what will be put back, in id order (folders, then files), as apply does
  PERFORM 1 FROM "BundleMaster" m
   WHERE m."nBundleid" IN (SELECT x.i FROM jsonb_to_recordset(run."jFolders") AS x(i uuid)) ORDER BY m."nBundleid" FOR UPDATE;
  PERFORM 1 FROM "BundleDetail" b
   WHERE b."nBundledetailid" IN (SELECT x.i FROM jsonb_to_recordset(run."jFiles") AS x(i uuid)) ORDER BY b."nBundledetailid" FOR UPDATE;
  INSERT INTO _at_undo
  SELECT 'file', x.i, x.o, x.n, b."nBundledetailid" IS NOT NULL,
         b."nBundledetailid" IS NOT NULL AND NULLIF(btrim(b."cTab"), '') IS DISTINCT FROM NULLIF(btrim(x.n), '')
    FROM jsonb_to_recordset(run."jFiles") AS x(i uuid, o text, n text)
    LEFT JOIN "BundleDetail" b ON b."nBundledetailid" = x.i AND b."nSectionid" = run."nSectionid" AND b."cStatus" = 'C';
  INSERT INTO _at_undo
  SELECT 'folder', x.i, x.o, x.n, m."nBundleid" IS NOT NULL,
         m."nBundleid" IS NOT NULL AND NULLIF(btrim(m."cBundletag"), '') IS DISTINCT FROM NULLIF(btrim(x.n), '')
    FROM jsonb_to_recordset(run."jFolders") AS x(i uuid, o text, n text)
    LEFT JOIN "BundleMaster" m ON m."nBundleid" = x.i AND m."nSectionid" = run."nSectionid";
  SELECT count(*) FILTER (WHERE "bConflict"), count(*) FILTER (WHERE NOT "bLive"),
         count(*) FILTER (WHERE "bLive" AND "cKind" = 'file'), count(*) FILTER (WHERE "bLive" AND "cKind" = 'folder')
    INTO nConflicts, nSkipped, nFiles, nFolders
    FROM _at_undo;
  IF nConflicts > 0 THEN
    OPEN ref FOR SELECT -1 AS msg, format('%s file(s) or folder(s) were changed after this run. Nothing was undone.', nConflicts) AS value;
    RETURN ref;
  END IF;

  -- an old tab comes back only if no other live file of the case has taken it since the run (a file that already
  -- shared it before the run, listed in d, does not count: the old duplicate comes back as it was)
  WITH back AS (
    SELECT x.i, x.o, lower(btrim(x.o)) AS t, COALESCE(x.d, '[]'::jsonb) AS d
      FROM jsonb_to_recordset(run."jFiles") AS x(i uuid, o text, n text, d jsonb)
      JOIN _at_undo u ON u."cKind" = 'file' AND u."nId" = x.i AND u."bLive"
     WHERE NULLIF(btrim(x.o), '') IS NOT NULL),
  cl AS (
    SELECT back.i, back.o, o."nBundledetailid" AS other, o."cFilename"::text AS oname
      FROM back
      JOIN "BundleDetail" o ON lower(btrim(o."cTab")) = back.t
     WHERE o."nSectionid" IN (SELECT sm."nSectionid" FROM "SectionMaster" sm WHERE sm."nCaseid" = run."nCaseid")
       AND o."cStatus" = 'C'
       AND o."nBundledetailid" NOT IN (SELECT x.i FROM jsonb_to_recordset(run."jFiles") AS x(i uuid))
       AND NOT back.d @> to_jsonb(o."nBundledetailid"))
  SELECT count(DISTINCT cl.i),
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundledetailid', c.i, 'cTab', c.o, 'nOtherid', c.other,
                                                       'cOtherFilename', c.oname)), '[]')
            FROM (SELECT * FROM cl ORDER BY cl.o, cl.i, cl.other LIMIT 200) c)
    INTO nClashes, jClashes
    FROM cl;
  IF nClashes > 0 THEN
    OPEN ref FOR SELECT -1 AS msg,
      format('%s old tab(s) are now used by other files in this case. Nothing was undone.', nClashes) AS value,
      jClashes AS "jClashes";
    RETURN ref;
  END IF;

  IF nFiles + nFolders > 0 THEN
    INSERT INTO "Batchlog" ("nCaseid", "nSectionid", "cFilename", "cBundleids", "cColumn", "nCreateId", "cStatus", "dUpdateDt")
    VALUES (run."nCaseid", run."nSectionid", 'Undo number tabs',
            (SELECT array_agg(DISTINCT x) FROM (
               SELECT b."nBundleid" AS x FROM _at_undo u JOIN "BundleDetail" b ON b."nBundledetailid" = u."nId"
                WHERE u."cKind" = 'file' AND u."bLive" AND b."nBundleid" IS NOT NULL
               UNION SELECT u."nId" FROM _at_undo u WHERE u."cKind" = 'folder' AND u."bLive") AS f),
            '["Bundle","cBundletag"],["Tab","cTab"]', nMasterid, 'C', now())
    RETURNING "Batchlog"."nBlogid" INTO nBlogid;
    INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
    SELECT nBlogid, u."nId", 'Tab', u."cNew", u."cOld", true FROM _at_undo u WHERE u."cKind" = 'file' AND u."bLive";
    INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
    SELECT nBlogid, b."nBundledetailid", 'Bundle', u."cNew", u."cOld", true
      FROM _at_undo u
      JOIN "BundleDetail" b ON b."nBundleid" = u."nId" AND b."nSectionid" = run."nSectionid" AND b."cStatus" = 'C'
     WHERE u."cKind" = 'folder' AND u."bLive";
    UPDATE "BundleDetail" b SET "cTab" = u."cOld", "dUpdateDt" = now(), "nUpdateId" = nMasterid
      FROM _at_undo u WHERE u."cKind" = 'file' AND u."bLive" AND b."nBundledetailid" = u."nId";
    UPDATE "BundleMaster" m SET "cBundletag" = u."cOld", "dUpdateDt" = now(), "nUpdateId" = nMasterid
      FROM _at_undo u WHERE u."cKind" = 'folder' AND u."bLive" AND m."nBundleid" = u."nId";
  END IF;
  UPDATE "AutotabRun" SET "nUndoBlogid" = nBlogid, "nUndoUserid" = nMasterid, "dUndoDt" = now()
   WHERE "AutotabRun"."nRunid" = run."nRunid";

  OPEN ref FOR SELECT 1 AS msg, 'Undone' AS value, nFiles AS "nFilesRestored", nFolders AS "nFoldersRestored",
                      nSkipped AS "nSkipped", nBlogid AS "nBlogid";
  RETURN ref;
END
$function$;

COMMIT;
