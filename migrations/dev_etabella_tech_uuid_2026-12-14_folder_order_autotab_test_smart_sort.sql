-- Test 1 of 3 for dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql: the smart A-Z order (PLAN 3.1a).
-- THROWAWAY DATABASE ONLY (named etabella_rg): it creates its own minimal tables. Never run it against a shared or
-- live database.
--
--   psql -v ON_ERROR_STOP=1 -d etabella_rg -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED". Folder names are made up: they copy
-- the shapes seen in real cases (number words, roman volumes, months, Arabic) without any client's names.

\set ON_ERROR_STOP on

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

\i :after

CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF; END $$;

-- Puts the names as sibling folders under a new parent, then reads them back in et_sibling_smart_order.
CREATE SEQUENCE t_seq;
CREATE FUNCTION t_sort(names text[]) RETURNS text LANGUAGE plpgsql AS $$
DECLARE sec uuid := gen_random_uuid(); par uuid := gen_random_uuid(); r text;
BEGIN
  INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename")
  SELECT ('00000000-0000-0000-0000-' || lpad(to_hex(nextval('t_seq')), 12, '0'))::uuid, sec, par, n
    FROM unnest(names) WITH ORDINALITY AS x(n, o) ORDER BY o;
  SELECT string_agg(COALESCE(b."cBundlename", '<null>'), ' | ' ORDER BY s."nOrder") INTO r
    FROM et_sibling_smart_order(sec, par) s JOIN "BundleMaster" b ON b."nBundleid" = s."nBundleid";
  RETURN r;
END $$;
CREATE FUNCTION t_key(name text) RETURNS text LANGUAGE sql AS $$ SELECT et_smart_sort_key(name, '[]'::jsonb) $$;

DO $$
BEGIN
  -- the key format: letters '1' + folded text; numbers '0' + 4-digit length + digits without leading zeros
  PERFORM t_same(t_key('A11.2'), '1a 0000211 000012', 'key of A11.2');
  PERFORM t_same(t_key('Volume 007'), '1volume 000017', 'leading zeros dropped');
  PERFORM t_same(t_key('0'), '000010', 'zero');
  PERFORM t_same(t_key(NULL), '2', 'null name sorts last');
  PERFORM t_same(t_key('   '), '2', 'blank name sorts last');
  PERFORM t_same(t_key(' - _ . '), '2', 'punctuation only sorts last');
  PERFORM t_same(t_key('1st Report'), t_key('1 Report'), 'rule 3: 1st is 1');
  PERFORM t_same(t_key('21ST report'), t_key('21 Report'), 'rule 3: 21ST is 21, any case');
  PERFORM t_same(t_key('4thly'), '000014 1thly', '4thly is not an ordinal');
  PERFORM t_same(t_key('ÉCOLE Ærø'), t_key('ecole aero'), 'Latin accents and case folded');
  PERFORM t_same(t_key('ملف ١٠'), t_key('ملف 10'), 'Arabic-Indic digits read as 0-9');
  PERFORM t_same(t_key('ملف'), '1ملف', 'Arabic letters kept');
  PERFORM t_same(t_key('Phone 2'), '1phone 000012', 'phone is not one');
  -- the series rules are off in the plain key: words stay words
  PERFORM t_same(t_key('Volume Two'), '1volume 1two', 'plain key keeps number words');
  PERFORM t_same(et_smart_sort_key('Volume Two', '["w:volume"]'), '1volume 000012', 'number word on when its series is on');
  PERFORM t_same(et_smart_sort_key('Volume Two', '["w:part"]'), '1volume 1two', 'another prefix does not count');
  PERFORM t_same(et_smart_sort_key('Volume IX', '["r:volume"]'), '1volume 000019', 'roman on');
  PERFORM t_same(et_smart_sort_key('Apr-21', '["m:"]'), '0000820210400', 'month with a 2-digit year: yyyymm00');
  PERFORM t_same(et_smart_sort_key('Volume Two', NULL), '1volume 1two', 'null series = none');
  -- the series candidates one name brings
  PERFORM t_same(array_to_string(et_smart_series('Volume IV'), ','), 'R:volume,r:volume', 'roman candidates');
  PERFORM t_same(array_to_string(et_smart_series('Bundle C'), ','), 'r:bundle', 'single roman letter');
  PERFORM t_same(array_to_string(et_smart_series('Bundle B'), ','), 'L:bundle', 'single non-roman letter');
  PERFORM t_same(array_to_string(et_smart_series('Third Party Testing'), ','), '', 'stop list: third party');
  PERFORM t_same(array_to_string(et_smart_series('Report March 2024'), ','), 'm:report', 'month group');
  PERFORM t_same(array_to_string(et_smart_series('Report 15 March 2024'), ','), 'm:report', 'day month year');
  -- a number before a month is a day only when a year follows it (real case: variation order "VO-12- Feb, March 2025")
  PERFORM t_same(array_to_string(et_smart_series('Report 28 Feb, March 2025'), ','), 'm:report 28,m:report 28 feb',
    'a number before a month without a year is not a day');
  PERFORM t_same(array_to_string(et_smart_series('Second Witness Statement of First Claimant'), ','),
                 'w:,w:second witness statement of', 'two number words, two prefixes');
END $$;

DO $$
BEGIN
  -- rule 4: number words, compounds, hundred
  PERFORM t_same(t_sort(ARRAY['Volume Three', 'Volume One', 'Volume Two', 'Volume Ten', 'Volume Eleven']),
    'Volume One | Volume Two | Volume Three | Volume Ten | Volume Eleven', 'number words');
  PERFORM t_same(t_sort(ARRAY['Part Twenty-One', 'Part Twenty', 'Part Nine', 'Part twenty two']),
    'Part Nine | Part Twenty | Part Twenty-One | Part twenty two', 'compound number words');
  PERFORM t_same(t_sort(ARRAY['Item One Hundred', 'Item Ninety-Nine', 'Item One Hundred and Five']),
    'Item Ninety-Nine | Item One Hundred | Item One Hundred and Five', 'hundred');
  PERFORM t_same(t_sort(ARRAY['Volume 2', 'Volume Three', 'Volume 1', 'Volume Four']),
    'Volume 1 | Volume 2 | Volume Three | Volume Four', 'digits and words mixed in one series');
  -- ordinal words
  PERFORM t_same(t_sort(ARRAY['Second Expert Report', 'First Expert Report', 'Third Expert Report',
                              'Tenth Expert Report', 'Twenty-First Expert Report']),
    'First Expert Report | Second Expert Report | Third Expert Report | Tenth Expert Report | Twenty-First Expert Report',
    'ordinal words');
  PERFORM t_same(t_sort(ARRAY['Witness Statement of Second Claimant', 'Witness Statement of First Claimant']),
    'Witness Statement of First Claimant | Witness Statement of Second Claimant', 'ordinal after the same text');
  -- rule 3: 1st, 2nd ... always numbers
  PERFORM t_same(t_sort(ARRAY['21st Statement', '2nd Statement', '1st Statement', '3rd Statement', '11th Statement']),
    '1st Statement | 2nd Statement | 3rd Statement | 11th Statement | 21st Statement', 'ordinal digits');
  -- rule 5: roman
  PERFORM t_same(t_sort(ARRAY['IX. Quantum', 'II. Facts', 'IV. Law', 'XI. Costs', 'III. Evidence', 'V. Relief', 'I. Introduction']),
    'I. Introduction | II. Facts | III. Evidence | IV. Law | V. Relief | IX. Quantum | XI. Costs', 'roman headings');
  PERFORM t_same(t_sort(ARRAY['Volume iv', 'Volume ii', 'Volume ix', 'Volume v']),
    'Volume ii | Volume iv | Volume v | Volume ix', 'lower-case roman');
  PERFORM t_same(t_sort(ARRAY['Exhibits Volume XI', 'Exhibits Volume II', 'Exhibits Volume IX', 'Exhibits Volume V', 'Exhibits Volume X']),
    'Exhibits Volume II | Exhibits Volume V | Exhibits Volume IX | Exhibits Volume X | Exhibits Volume XI', 'exhibit volumes II-XI');
  -- the series guard: lone letters and lone words stay words
  PERFORM t_same(t_sort(ARRAY['Bundle C', 'Bundle A', 'Bundle D', 'Bundle B']),
    'Bundle A | Bundle B | Bundle C | Bundle D', 'letters A-D');
  PERFORM t_same(t_sort(ARRAY['Bundle M', 'Bundle C', 'Bundle X']),
    'Bundle C | Bundle M | Bundle X', 'C, M, X without a II-style numeral stay letters');
  PERFORM t_same(t_sort(ARRAY['Annex IV', 'Annex B', 'Annex II']),
    'Annex B | Annex II | Annex IV', 'a plain letter among them keeps them all letters');
  PERFORM t_same(t_sort(ARRAY['Third Party Testing', 'Expert Reports', 'Correspondence']),
    'Correspondence | Expert Reports | Third Party Testing', 'a lone number word stays a word');
  PERFORM t_same(t_sort(ARRAY['Volume Two', 'Part One']), 'Part One | Volume Two', 'different text before: no series');
  PERFORM t_same(t_sort(ARRAY['May Correspondence', 'Board Minutes']), 'Board Minutes | May Correspondence', 'a lone month stays a word');
  -- stop list inside a series
  PERFORM t_same(t_sort(ARRAY['Third Party Claims', 'First Report', 'Second Report', 'Fourth Report']),
    'First Report | Second Report | Fourth Report | Third Party Claims', 'stop list: third party');
  PERFORM t_same(t_sort(ARRAY['Two Reports', 'One Report', 'One-off Payments']),
    'One Report | Two Reports | One-off Payments', 'stop list: one-off');
  PERFORM t_same(t_sort(ARRAY['Second Instance Decision', 'First Instance Decision', 'Appeal']),
    'Appeal | First Instance Decision | Second Instance Decision', 'stop list: first instance');
  -- rule 6: months
  PERFORM t_same(t_sort(ARRAY['March 2023', 'January 2024', 'Apr-21', 'December 2023', 'Feb 2024']),
    'Apr-21 | March 2023 | December 2023 | January 2024 | Feb 2024', 'months with years');
  PERFORM t_same(t_sort(ARRAY['Report March', 'Report January', 'Report February']),
    'Report January | Report February | Report March', 'months without years');
  PERFORM t_same(t_sort(ARRAY['Hearing March 15, 2024', 'Hearing April 2, 2024', 'Hearing March 1, 2024', 'Hearing March 2023']),
    'Hearing March 2023 | Hearing March 1, 2024 | Hearing March 15, 2024 | Hearing April 2, 2024', 'month day year');
  -- a number before a month without a year stays a number (real case: variation orders)
  PERFORM t_same(t_sort(ARRAY['VO-12- Feb, March 2025', 'VO-11-Sept,oct2023, Mar2025', 'VO-10 Jan 2024']),
    'VO-10 Jan 2024 | VO-11-Sept,oct2023, Mar2025 | VO-12- Feb, March 2025', 'reference number before a month');
  PERFORM t_same(t_sort(ARRAY['15 March 2024', '2 April 2024', '1 March 2024', 'March 15, 2023']),
    'March 15, 2023 | 1 March 2024 | 15 March 2024 | 2 April 2024', 'day month year');
  PERFORM t_same(t_sort(ARRAY['Minutes 28 Feb', 'Minutes 3 Mar']),
    'Minutes 3 Mar | Minutes 28 Feb', 'day month without a year: plain order');
  PERFORM t_same(t_sort(ARRAY['2024 March', '2023 December', '2024 January']),
    '2023 December | 2024 January | 2024 March', 'year month');
  -- digits, levels, scripts, case, blanks
  PERFORM t_same(t_sort(ARRAY['1.2.13 Costs', '1.2.2 Facts', '1.10 Law', '1.9 Intro']),
    '1.2.2 Facts | 1.2.13 Costs | 1.9 Intro | 1.10 Law', 'multi-level numbers');
  PERFORM t_same(t_sort(ARRAY['ملف ١٠', 'ملف ٢', 'ملف ١']), 'ملف ١ | ملف ٢ | ملف ١٠', 'Arabic-Indic digits');
  PERFORM t_same(t_sort(ARRAY['ب', 'أ']), 'أ | ب', 'Arabic letters');
  PERFORM t_same(t_sort(ARRAY['beta', 'Alpha', 'alpha2', 'Écoles', 'ecole']), 'Alpha | alpha2 | beta | ecole | Écoles', 'case and accents');
  PERFORM t_same(t_sort(ARRAY['Zed', '', 'Alpha', NULL]), 'Alpha | Zed |  | <null>', 'blanks last');
  PERFORM t_same(t_sort(ARRAY['Phone 10', 'Phone 2']), 'Phone 2 | Phone 10', 'phone is not one');
  -- rule 7: ties are always broken the same way
  PERFORM t_same(t_sort(ARRAY['Volume Two', 'volume 2', 'Volume 2', 'Volume 02']),
    'Volume 02 | Volume 2 | volume 2 | Volume Two', 'ties: plain, then exact name');
  PERFORM t_same(t_sort(ARRAY['Same', 'Same', 'Same']), 'Same | Same | Same', 'equal names');
END $$;

-- equal names: by id, every time
DO $$
DECLARE sec uuid := gen_random_uuid(); par uuid := gen_random_uuid(); a text; b text;
BEGIN
  INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename") VALUES
    ('00000000-0000-0000-0000-00000000ff03', sec, par, 'Same'), ('00000000-0000-0000-0000-00000000ff01', sec, par, 'Same'),
    ('00000000-0000-0000-0000-00000000ff02', sec, par, 'Same');
  SELECT string_agg(right("nBundleid"::text, 2), ',' ORDER BY "nOrder") INTO a FROM et_sibling_smart_order(sec, par);
  SELECT string_agg(right("nBundleid"::text, 2), ',' ORDER BY "nOrder") INTO b FROM et_sibling_smart_order(sec, par);
  PERFORM t_same(a, '01,02,03', 'equal names by id');
  PERFORM t_same(b, a, 'same answer twice');
  -- the top of a section (no parent) is a sibling group too
  INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename") VALUES
    ('00000000-0000-0000-0000-00000000fe01', sec, NULL, 'Volume Two'), ('00000000-0000-0000-0000-00000000fe02', sec, NULL, 'Volume One');
  SELECT string_agg(right("nBundleid"::text, 2), ',' ORDER BY "nOrder") INTO a FROM et_sibling_smart_order(sec, NULL);
  PERFORM t_same(a, '02,01', 'top of the section');
  -- another section's folders are not siblings
  SELECT count(*)::text INTO a FROM et_sibling_smart_order(gen_random_uuid(), par);
  PERFORM t_same(a, '0', 'other section');
END $$;

-- the key is IMMUTABLE and PARALLEL SAFE (it can be used in an index or a generated column later)
DO $$
BEGIN
  PERFORM t_same((SELECT string_agg(proname || ':' || provolatile::text || proparallel::text, ',' ORDER BY proname) FROM pg_proc
                   WHERE proname IN ('et_smart_sort_key', 'et_smart_series', 'et_smart_tokens', 'et_smart_groups')),
                 'et_smart_groups:is,et_smart_series:is,et_smart_sort_key:is,et_smart_tokens:is', 'volatility');
END $$;

\echo ALL CHECKS PASSED
