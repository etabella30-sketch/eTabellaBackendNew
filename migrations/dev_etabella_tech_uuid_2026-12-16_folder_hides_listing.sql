-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 15:11:28-15:11:29 IST, from the S2 session, on the owner's yes in
-- chat ("Apply the listing script on prod"). File applied = this script as committed in 92cfdaebf (LF, file md5
-- 76f7afa34b45caba3a5ab8a6a985d3e1; this header is the only later change). Read-only checks: before 15:10:40 the four
-- bodies were the "before" md5s below; after, the four "after" md5s below, jit=off, owner vultradmin (grants kept by CREATE OR REPLACE).
-- Live probe (read only, page 1 of 35 calls, 15:10:49 and 15:11:55 IST): 27 calls by members without hide rows gave
-- the same rows (26 byte-identical; 1 = the same 34 folders with two pairs of same-tag same-name folders in the other
-- order, proven by hash: et_bundles' ROW_NUMBER has no tie-break, before or after); another member's private section
-- root 3 -> 0 rows; folder search under another member's private folder (F1) 2 -> 1 row. Rollback not run.
--
-- Finding S2 (High, 2026-12-16; FE side-session note S2-folder-hides-ignored-findings-2026-12-16.md), Phase 2 part 1 =
-- folder listing, plus audit fix F1 (xsec-folder-links-findings-2026-12-16.md, X1). Owner 2026-12-16: "approve S2
-- Phase 2"; F1 approved with audit D5. Requires Phase 1 (dev_etabella_tech_uuid_2026-12-16_search_folder_hides.sql:
-- helpers et_hidden_folder_ids and et_section_visible). What callers got before this script:
--   S2-d  et_bundledetail (folder listing) and et_bundles / elastic.et_bundles (sub-folders) answered a folder hidden
--         from the caller when asked by id, and everything below a hidden folder that had no row of its own (folders
--         made after the hide);
--   S2-e  et_bundle_search (sidebar "Search folders") matched folders below a hidden folder and showed the hidden
--         parents above a match;
--   S2-f  all four answered another member's private section by id (core bundle folders, documents, assignments);
--   X1    et_bundle_search climbed from a match into another member's private folder (cross-section parent links)
--         and handed out its name and section id.
-- After this script:
--   (1) a folder hidden from the caller, or below one at any depth, and its documents are left out everywhere in
--       these four (super admins are not limited by folder hides, as before, D2 a);
--   (2) a private section the caller does not own, is not shared and is not a super admin for answers nothing (D4 a);
--   (3) a document assigned or shared into a folder is left out when its own folder is hidden from the caller (D3 a);
--       file hides (BDPermission) now also apply to the listing's "shared" block, as they already did elsewhere;
--   (4) the folder search climbs only into parents the caller may see (not hidden; shared section, own section, or a
--       CB folder shared with them). A parent in another section the caller may read is still shown, so members
--       without hides see exactly what they saw before; another member's private folder is never shown (F1);
--   (5) all four run with jit off (as the S1 and Phase 1 functions).
--   (6) X-CASE (Critical, found 2026-12-16 while building this script): et_bundledetail with NO nBundleid answered
--       every document of the database. Fixed on production at 14:07 IST by the hotfix (BE 19a13052e, migration
--       dev_etabella_tech_uuid_2026-12-16_bundledetail_cross_case_hotfix.sql); that body is this script's "before"
--       and its condition is kept as it is.
-- A caller without hide rows, in a section they may read, gets byte-identical answers (test: parity calls; scratch
-- copy of the isolated stack: recorded calls before/after). Columns, keys and paging are unchanged: no coreapi or
-- front-end change. Opening a document by id is part 2 (folder_hides_doc_open); downloads and the rest: Phase 3.
--
-- Production bodies (read only 2026-12-16, last at 14:24 IST), md5 of pg_get_functiondef with carriage returns removed:
--   public.et_bundles(json,refcursor)          before 6f50b4138cd304f9e48d13d576439608  after ba03f025d00754ef69466fffa7886f88
--   elastic.et_bundles(json,refcursor)         before 30e89825b5a1f0364cd0de9245f62418  after 4e9ac798797001e8fbf6d2713ed00ab4
--   public.et_bundle_search(json,refcursor)    before 6c8a9bc30380ba16f4bfeb671f9eea1f  after b2909accfba9c21a0a37db20e1674b7c
--   public.et_bundledetail(json,refcursor)     before 087cc9f02b5dc62656ca798b796b79bb  after 45cba4fc9f031f0fa0f5f8269a3b93e3
-- No table, no row: nothing is written when the script runs. Re-runnable (CREATE OR REPLACE).
-- Refuses to run on any database but etabella_tech_uuid (and the test databases); on production it refuses when the
-- Phase 1 helpers are missing or a body is neither the one this was written against nor this script's own.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_folder_hides_listing_rollback.sql (the four bodies before; no data).
-- Test (new schema-only scratch database): dev_etabella_tech_uuid_2026-12-16_folder_hides_listing_test.sql.
-- =====================================================================================================================

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') AND current_database() NOT LIKE 'etabella\_scratch\_s2%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF current_database() = 'etabella_tech_uuid' THEN
    IF to_regprocedure('public.et_hidden_folder_ids(uuid)') IS NULL OR to_regprocedure('public.et_section_visible(uuid,uuid)') IS NULL THEN
      RAISE EXCEPTION 'Phase 1 (dev_etabella_tech_uuid_2026-12-16_search_folder_hides.sql) is not applied: its helpers are missing; nothing changed.';
    END IF;
    IF md5(replace(pg_get_functiondef('public.et_bundles(json,refcursor)'::regprocedure), chr(13), '')) NOT IN ('6f50b4138cd304f9e48d13d576439608', 'ba03f025d00754ef69466fffa7886f88') THEN
      RAISE EXCEPTION 'public.et_bundles(json,refcursor) is not the body this script was written against; nothing changed.';
    END IF;
    IF md5(replace(pg_get_functiondef('elastic.et_bundles(json,refcursor)'::regprocedure), chr(13), '')) NOT IN ('30e89825b5a1f0364cd0de9245f62418', '4e9ac798797001e8fbf6d2713ed00ab4') THEN
      RAISE EXCEPTION 'elastic.et_bundles(json,refcursor) is not the body this script was written against; nothing changed.';
    END IF;
    IF md5(replace(pg_get_functiondef('public.et_bundle_search(json,refcursor)'::regprocedure), chr(13), '')) NOT IN ('6c8a9bc30380ba16f4bfeb671f9eea1f', 'b2909accfba9c21a0a37db20e1674b7c') THEN
      RAISE EXCEPTION 'public.et_bundle_search(json,refcursor) is not the body this script was written against; nothing changed.';
    END IF;
    IF md5(replace(pg_get_functiondef('public.et_bundledetail(json,refcursor)'::regprocedure), chr(13), '')) NOT IN ('087cc9f02b5dc62656ca798b796b79bb', '45cba4fc9f031f0fa0f5f8269a3b93e3') THEN
      RAISE EXCEPTION 'public.et_bundledetail(json,refcursor) is not the body this script was written against; nothing changed.';
    END IF;
  END IF;
END $guard$;

CREATE OR REPLACE FUNCTION public.et_bundles(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
 SET jit = off
AS $function$
declare nMasterid uuid;pageNumber int;offsetCount int;perPage int default 2000;nSectionid uuid;nBundleid uuid;
isAdmin boolean default false;
bSuper boolean := false;bSee boolean := false; -- 2026-12-16 S2 Phase 2
BEGIN
nMasterid := (parameter ->>'nMasterid')::uuid;
pageNumber := coalesce((parameter ->>'pageNumber')::int, 1);
offsetCount := (pageNumber - 1) * perPage;
nBundleid := coalesce((parameter ->>'nBundleid')::uuid, null);
nSectionid := (parameter ->>'nSectionid')::uuid;

	select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;
	-- 2026-12-16 S2 Phase 2: a folder hide covers the folder and every folder below it, also folders made after
	-- the hide (et_hidden_folder_ids); super admins are not limited by folder hides (D2 a). A private section
	-- answers only its owner, the people it is shared with and super admins (et_section_visible).
	bSuper := coalesce(isAdmin, false);
	bSee := coalesce(public.et_section_visible(nMasterid, nSectionid), false);

OPEN ref1 FOR
with hid as materialized
(
    select h as "nBundleid" from public.et_hidden_folder_ids(nMasterid) h where not bSuper
),
base as
(
    select b."nBundleid",
           coalesce(b."nParentBundleid", null) "nParentBundleid",
           b."cBundlename",
           b."cBundletag",
           b."nFileCount",
           b."nFileCountDescendant",
           b."nHierarchyDepth",
           EXISTS (
             SELECT 1 FROM "BundleMaster" c WHERE c."nParentBundleid" = b."nBundleid"
           ) AS "bHasChildren",
           split_hierarchical_sort_multi(b."cBundletag", ARRAY['.', '-'])  tag_parts,
           split_hierarchical_sort_multi(b."cBundlename", ARRAY['.', '-']) name_parts
    from "BundleMaster" b
    left join "BMPermission" p on p."nUserid" = nMasterid and p."nBundleid" = b."nBundleid"
    where case when isAdmin then true else p."nBMPid" is null end
      and bSee
      and not exists (select 1 from hid where hid."nBundleid" = b."nBundleid")
      and b."nSectionid" = nSectionid
      and case when nBundleid is not null then b."nParentBundleid" = nBundleid else b."nParentBundleid" is null end
),
flags as
(
    -- roman sort kicks in ONLY when every non-empty first segment in this
    -- result set is a valid roman numeral (protects A/B/C, CCC-1, R-2 tags)
    select coalesce(bool_and(roman_to_int(tag_parts[1])  is not null) filter (where tag_parts[1]  <> ''), false) tags_all_roman,
           coalesce(bool_and(roman_to_int(name_parts[1]) is not null) filter (where name_parts[1] <> ''), false) names_all_roman
    from base
),
bundle as
(
    select ROW_NUMBER() OVER(ORDER BY
               case when f.tags_all_roman and roman_to_int(b.tag_parts[1]) is not null
                    then array_cat(ARRAY[lpad(roman_to_int(b.tag_parts[1])::text, 10, '0')], b.tag_parts[2:])
                    else b.tag_parts
               end,
               case when f.names_all_roman and roman_to_int(b.name_parts[1]) is not null
                    then array_cat(ARRAY[lpad(roman_to_int(b.name_parts[1])::text, 10, '0')], b.name_parts[2:])
                    else b.name_parts
               end
           ) serial,
           b."nBundleid", b."nParentBundleid", b."cBundlename", b."cBundletag",
           b."nFileCount", b."nFileCountDescendant", b."nHierarchyDepth", b."bHasChildren"
    from base b
    cross join flags f
)
select * from bundle
order by serial
LIMIT perPage
OFFSET offsetCount
;
RETURN NEXT ref1;

END;
$function$;

CREATE OR REPLACE FUNCTION elastic.et_bundles(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
 SET jit = off
AS $function$
declare
    nMasterid uuid;
    pageNumber int;
    offsetCount int;
    perPage int default 2000;
    nSectionid uuid;
    nBundleid uuid;
    isAdmin boolean default false;
    jElasticBundles jsonb;
    target_parent uuid;
    bSee boolean := false; -- 2026-12-16 S2 Phase 2
BEGIN
    nMasterid := parameter->>'nMasterid';
    pageNumber := coalesce((parameter->>'pageNumber')::int, 1);
    offsetCount := (pageNumber - 1) * perPage;
    nBundleid := coalesce((parameter->>'nBundleid')::uuid, '00000000-0000-0000-0000-000000000000');
    nSectionid := parameter->>'nSectionid';
    jElasticBundles := parameter->>'jElasticBundles';
    target_parent := coalesce(nBundleid, '00000000-0000-0000-0000-000000000000'::uuid);

    SELECT "isAdmin" INTO isAdmin FROM "UserMaster" WHERE "nUserid" = nMasterid;
    -- 2026-12-16 S2 Phase 2: a folder hide covers the folder and every folder below it, also folders made after
    -- the hide (et_hidden_folder_ids); super admins are not limited by folder hides (D2 a). A private section
    -- answers only its owner, the people it is shared with and super admins (et_section_visible).
    bSee := coalesce(public.et_section_visible(nMasterid, nSectionid), false);

    OPEN ref1 FOR
    WITH RECURSIVE hid AS MATERIALIZED (
        SELECT h AS "nBundleid" FROM public.et_hidden_folder_ids(nMasterid) h WHERE NOT coalesce(isAdmin, false)
    ),
    walk_up AS (
        -- Start from the input bundle IDs
        SELECT b."nBundleid",
               coalesce(b."nParentBundleid", '00000000-0000-0000-0000-000000000000'::uuid) AS "nParentBundleid",
               0 AS depth
        FROM public."BundleMaster" b
        WHERE b."nSectionid" = nSectionid
          AND b."nBundleid" IN (
              SELECT (value::uuid)
              FROM jsonb_array_elements_text(coalesce(jElasticBundles, '[]'::jsonb))
          )

        UNION ALL

        -- Walk up to parent
        SELECT p."nBundleid",
               coalesce(p."nParentBundleid", '00000000-0000-0000-0000-000000000000'::uuid) AS "nParentBundleid",
               w.depth + 1
        FROM public."BundleMaster" p
        JOIN walk_up w ON w."nParentBundleid" = p."nBundleid"
        WHERE p."nSectionid" = nSectionid
          -- Stop when we've reached the target parent level
          AND w."nParentBundleid" != target_parent
          -- Safety limit
          AND w.depth < 50
    )
    SELECT DISTINCT m."nBundleid", m."cBundlename", m."nParentBundleid", m."cBundletag",
           m.sorted_bundletag, m.sorted_name
    FROM walk_up w
    JOIN public."BundleMaster" m ON m."nBundleid" = w."nBundleid"
    LEFT JOIN "BMPermission" p ON p."nUserid" = nMasterid AND p."nBundleid" = m."nBundleid"
    WHERE w."nParentBundleid" = target_parent
      AND m."nSectionid" = nSectionid
      AND (CASE WHEN isAdmin THEN TRUE
           ELSE coalesce(p."nBMPid", null) IS NOT DISTINCT FROM NULL
           END)
      AND bSee
      AND NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = m."nBundleid")
    ORDER BY m.sorted_bundletag, m.sorted_name;

    RETURN NEXT ref1;
END;
$function$;

CREATE OR REPLACE FUNCTION public.et_bundle_search(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
 SET jit = off
AS $function$
DECLARE
  nMasterid  uuid;
  nSectionid uuid;
  nCaseid    uuid;
  cSearch    text;
  isAdmin    boolean default false;
  bSuper     boolean := false;  -- 2026-12-16 S2 Phase 2
BEGIN
  nMasterid  := (parameter ->> 'nMasterid')::uuid;
  nSectionid := nullif(parameter ->> 'nSectionid', '')::uuid;
  nCaseid    := nullif(parameter ->> 'nCaseid', '')::uuid;
  cSearch    := btrim(coalesce(parameter ->> 'cSearch', ''));

  SELECT "isAdmin" INTO isAdmin FROM "UserMaster" WHERE "nUserid" = nMasterid;
  bSuper := coalesce(isAdmin, false);

  OPEN ref1 FOR
  WITH RECURSIVE
  -- 2026-12-16 S2 Phase 2: folders hidden from the caller: their BMPermission folders and every folder below them,
  -- also folders made after the hide (et_hidden_folder_ids). Super admins are not limited by folder hides (D2 a).
  hid AS MATERIALIZED (
    SELECT h AS "nBundleid" FROM public.et_hidden_folder_ids(nMasterid) h WHERE NOT bSuper
  ),
  -- 0. Bundles a NON-admin caller may see inside a CB Private Bundle that isn't
  --    theirs: the subtree of every bundle shared with them (BDShare, bundle-
  --    level share = nBundledetailid IS NULL). `is_root` flags the directly-
  --    shared bundles so the ancestor walk (CTE 2) can stop there. Empty for
  --    admins (they bypass the gate) and for callers with no shares.
  shared_cb AS (
    SELECT s."nBundleid", ARRAY[s."nBundleid"] AS path, true AS is_root
    FROM "BDShare" s
    WHERE NOT isAdmin
      AND s."nUserid"         = nMasterid
      AND s."nBundledetailid" IS NULL
      AND s."nBundleid"       IS NOT NULL
    UNION ALL
    SELECT c."nBundleid", sc.path || c."nBundleid", false
    FROM "BundleMaster" c
    JOIN shared_cb sc ON c."nParentBundleid" = sc."nBundleid"
    WHERE NOT (c."nBundleid" = ANY(sc.path))
  ),
  -- 1. Direct name / tag matches at ANY depth (trigram-indexed), scoped to what
  --    the caller is entitled to see (see header). Capped so a 1-char query
  --    can't return everything.
  matches AS (
    SELECT b."nBundleid"
    FROM "BundleMaster" b
    JOIN "SectionMaster" sm ON sm."nSectionid" = b."nSectionid"
    LEFT JOIN "BMPermission" p
           ON p."nUserid" = nMasterid AND p."nBundleid" = b."nBundleid"
    WHERE cSearch <> ''
      AND (CASE WHEN nSectionid IS NOT NULL THEN b."nSectionid" = nSectionid
                ELSE sm."nCaseid" = nCaseid END)
      AND (
              isAdmin
          OR (sm."nUserid" IS NULL     AND p."nBMPid" IS NULL)                              -- global sections
          OR (sm."nUserid" = nMasterid AND p."nBMPid" IS NULL)                              -- caller's own per-user section
          OR (sm."cFoldertype" = 'CB'  AND b."nBundleid" IN (SELECT "nBundleid" FROM shared_cb))  -- CB shared with caller
      )
      -- 2026-12-16 S2: not hidden from the caller, nor below a folder hidden from them (the own-row check above misses
      -- folders made after the hide)
      AND (bSuper OR NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = b."nBundleid"))
      AND ( b."cBundlename" ILIKE '%' || cSearch || '%'
         OR b."cBundletag"  ILIKE '%' || cSearch || '%' )
    LIMIT 500
  ),
  -- 2. Walk UP to collect each match's ancestors for display context. STOP at a
  --    directly-shared bundle (its ancestors are the owner's and weren't shared)
  --    and guard cycles.
  forest AS (
    SELECT b."nBundleid", b."nParentBundleid",
           ARRAY[b."nBundleid"] AS path, false AS is_cycle
    FROM "BundleMaster" b
    WHERE b."nBundleid" IN (SELECT "nBundleid" FROM matches)
    UNION ALL
    SELECT p."nBundleid", p."nParentBundleid",
           f.path || p."nBundleid", p."nBundleid" = ANY(f.path)
    FROM "BundleMaster" p
    JOIN forest f ON f."nParentBundleid" = p."nBundleid"
    LEFT JOIN "SectionMaster" ps ON ps."nSectionid" = p."nSectionid"
    WHERE NOT f.is_cycle
      AND f."nBundleid" NOT IN (SELECT "nBundleid" FROM shared_cb WHERE is_root)
      -- 2026-12-16 S2-e / audit F1: climb only into a parent the caller may see: not hidden from them, and in a shared
      -- section, their own section, or a CB folder shared with them. A parent in a section the caller may read stays,
      -- also across sections; another member's private folder (a cross-section link) is never handed out. Super
      -- admins: every parent, as before.
      AND (bSuper OR ps."nSectionid" IS NULL OR (
            (ps."nUserid" IS NULL OR ps."nUserid" = nMasterid
             OR (ps."cFoldertype" = 'CB' AND p."nBundleid" IN (SELECT "nBundleid" FROM shared_cb)))
            AND NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = p."nBundleid")))
  ),
  nodes AS ( SELECT DISTINCT "nBundleid" FROM forest )
  SELECT
    b."nBundleid",
    b."nParentBundleid",
    b."nSectionid",
    sm."cFolder",
    sm."cFoldertype",
    b."cBundlename",
    b."cBundletag",
    b."nHierarchyDepth",
    b."nFileCount",
    b."nFileCountDescendant",
    EXISTS (SELECT 1 FROM "BundleMaster" c
            WHERE c."nParentBundleid" = b."nBundleid") AS "bHasChildren",
    (b."nBundleid" IN (SELECT "nBundleid" FROM matches)) AS "bIsMatch"
  FROM "BundleMaster" b
  JOIN nodes n           ON n."nBundleid"  = b."nBundleid"
  JOIN "SectionMaster" sm ON sm."nSectionid" = b."nSectionid"
  ORDER BY
    b."nHierarchyDepth",
    split_hierarchical_sort_multi(b."cBundletag",  ARRAY['.', '-']),
    split_hierarchical_sort_multi(b."cBundlename", ARRAY['.', '-']);

  RETURN NEXT ref1;
END;
$function$;

CREATE OR REPLACE FUNCTION public.et_bundledetail(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
 SET jit = off
AS $function$
declare 
    nMasterid uuid;
    pageNumber int;
    offsetCount int;
    perPage int default 30;
    nSectionid uuid;
    nBundleid uuid;
    explicit_null boolean := false;
    last_nBundledetailid uuid;
    cFiletype text;
    cSortby text;
    cSorttype text;
    sql_query text;
    isAdmin boolean default false;
    cFoldertype text;
	nStarttabid uuid;nEndtabid uuid;
	jFilter jsonb default '[]'::jsonb;
	filter_string text := '';
	filter_condition text := '';
	jFTypes jsonb default '[]'::jsonb;
	bSuper boolean := false;cHid text;cGate text := ''; -- 2026-12-16 S2 Phase 2
BEGIN
-- select * from public.et_bundledetail_test ('{"nSectionid":"e38b6eff-b7dc-43cb-a4f5-8253e696dec6","nBundleid":"b111023e-078c-47f4-bbf8-3a07ae037e10","pageNumber":1,"cSearch":"","cFiletype":"ALL","cSortby":"cTab","cSorttype":"ASC","nStarttabid":null,"nEndtabid":null,"jFilter":"[{\"name\":\"LINK\",\"type\":\"V\",\"value\":[\"I\"]}]","nMasterid":"ba561c55-81f5-4180-8934-2ce6dcaa096c"}','r1');fetch all in "r1";

    nMasterid := (parameter ->>'nMasterid')::uuid;
    pageNumber := coalesce((parameter ->>'pageNumber')::int, 1);
    offsetCount := (pageNumber - 1) * perPage;
    
    IF parameter::jsonb ? 'nBundleid' AND parameter->>'nBundleid' IS NULL THEN
        explicit_null := true;
        nBundleid := NULL;
    ELSE
        nBundleid := (parameter ->>'nBundleid')::uuid;
    END IF;
    
    nSectionid := (parameter ->>'nSectionid')::uuid;
    last_nBundledetailid := (parameter ->>'last_nBundledetailid')::uuid;
    cFiletype := parameter ->>'cFiletype';
    cSortby := coalesce((parameter ->>'cSortby'), 'cTab');
    cSorttype := coalesce((parameter ->>'cSorttype'), 'ASC');
    nStarttabid := coalesce((parameter ->>'nStarttabid')::uuid, null);
    nEndtabid := coalesce((parameter ->>'nEndtabid')::uuid, null);
	jFilter := coalesce((parameter->>'jFilter')::jsonb,'[]'::jsonb);
	jFTypes := coalesce((parameter->>'jFTypes')::jsonb,'[]'::jsonb);
    
    cSortby := case when cSortby = 'cBundletag' then 'cTab' else cSortby end;
    -- sec 2026-09-23: cSorttype is spliced unquoted into ORDER BY - only ASC / DESC reach the SQL
    cSorttype := case when upper(btrim(cSorttype, E' \t\r\n')) = 'DESC' then 'DESC' else 'ASC' end;

    filter_condition := 'filterdata AS (
        SELECT cr.* 
        FROM cr
    )';

	RAISE NOTICE 'jFilter - %',jFilter;

	

    IF jsonb_array_length(jFilter) > 0 THEN
        BEGIN
            filter_string := (select filter_whereclause_2(jFilter,'FILES'));
            
            IF filter_string IS NOT NULL AND filter_string != '' THEN
                filter_condition := 'incomming_links AS (
						select l."nBundledetailid",f."nUserid" from "FactMaster" f 
						join "FMLinks" l on l."nFSid" = f."nFSid"
						where f."nUserid" = ''' || nMasterid || '''::uuid 		
							union all 						
						select l."nBundledetailid",d."nUserid" from "DocMaster" d
						join "DMLinks" l on l."nDocid" = d."nDocid"
						where d."nUserid" = ''' || nMasterid || '''::uuid				
				),filter AS ( 
                    select cr."nBundledetailid"
                    from cr		
                    left join "FactMaster" f on cr."nBundledetailid" = f."nBundledetailid" and f."nUserid" = ''' || nMasterid || '''::uuid
					left join "FactDetail" d on d."nFSid" = f."nFSid"
					left join "BDTasks" bt on bt."nBundledetailid" = cr."nBundledetailid" and bt."nUserid" = ''' || nMasterid || '''::uuid
					left JOIN "FMContact" fc ON f."nFSid" = fc."nFSid"
                    left join "FMTasks" ft on ft."nFSid" = f."nFSid"	
                    left join "TaskDetail" td on td."nTaskid" = ft."nTaskid" or td."nTaskid" =  bt."nTaskid"		
                    LEFT join "FMIssue" fi on fi."nFSid" = ft."nFSid" or fi."nFSid" = f."nFSid"
                    LEFT join "RIssueMaster" i on i."nIid" = fi."nIssueid"
                    LEFT JOIN "IssueCategory" im ON im."nICid" = i."nICid"
                    LEFT join "TaskShared" ts on ts."nTaskid" = ft."nTaskid"
					left join "DocMaster" idl on idl."nBundledetailid" = cr."nBundledetailid" and idl."nUserid" = ''' || nMasterid || '''::uuid 
					left join "FMLinks" ofl on ofl."nFSid" = f."nFSid"
					left join incomming_links ifs on ifs."nBundledetailid" = cr."nBundledetailid"
					where (' || filter_string || ') and
					(f."nUserid" = ''' || nMasterid || '''::uuid or bt."nUserid" = ''' || nMasterid || '''::uuid  or idl."nUserid" = ''' || nMasterid || '''::uuid or ifs."nBundledetailid" = cr."nBundledetailid" or (' || jsonb_array_length(jFilter) || ' = 1  and '|| quote_literal((jFilter[0]->>'name')) || ' = ''DATE'' ))
					
                    group by cr."nBundledetailid"
                ),
                filterdata AS (
                    SELECT cr.* 
                    FROM cr
                    JOIN filter ON filter."nBundledetailid" = cr."nBundledetailid"
                )';
            END IF;
        EXCEPTION WHEN OTHERS THEN
        END;
    END IF;

    raise notice 'Filter % ,filter_condition %, explicit_null: %, nBundleid: %', 
                 filter_string, filter_condition, explicit_null, nBundleid;
    select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;
    -- 2026-12-16 S2 Phase 2: a folder hide covers the folder and every folder below it, also folders made after
    -- the hide (et_hidden_folder_ids); super admins are not limited by folder hides (D2 a). A private section
    -- answers only its owner, the people it is shared with and super admins (et_section_visible).
    -- File hides (BDPermission) apply to every block, as they already did in ar and assign. A document assigned or
    -- shared into a folder is left out when its own folder is hidden from the caller (D3 a).
    bSuper := coalesce(isAdmin, false);
    cHid := CASE WHEN bSuper THEN 'SELECT NULL::uuid AS "nBundleid" WHERE false'
                 ELSE 'SELECT h AS "nBundleid" FROM public.et_hidden_folder_ids(' || quote_literal(nMasterid::text) || '::uuid) h' END;
    IF NOT coalesce(public.et_section_visible(nMasterid, nSectionid), false) THEN
        cGate := ' AND false';
    END IF;

    sql_query := '
    WITH hid AS MATERIALIZED (' || cHid || '), ar AS (
        SELECT bd."nBundledetailid", bd."nBundleid", bd."cFilename" AS "cName", bd."cTab", bd."cExhibitno",bm."cBundletag",sorted_tab,bd.sorted_name,sorted_page,sorted_exhibitno,start_date, sorted_intrestdt,sorted_description,sorted_author,
               bd."cPage", bd."cRefpage", bd."cFilesize", bd."cFiletype", bd."dIntrestDt", bd."cDesc" AS "cDescription", bd."cIsindex",bd."cAuthor",bd."cPage" "cPageRange"
        FROM "BundleDetail" bd    
        LEFT JOIN "BDPermission" bp ON bp."nUserid" = ''' || nMasterid || '''::uuid AND bp."nBundledetailid" = bd."nBundledetailid"
		left join "BundleMaster" bm on bd."nBundleid" = bm."nBundleid"
        WHERE bd."nSectionid" = ''' || nSectionid || '''::uuid 
          AND ' || CASE WHEN explicit_null THEN '
		  coalesce(bd."nBundleid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid
		  ' 
                    WHEN nBundleid IS NULL THEN '1=1' 
                    ELSE 'bd."nBundleid" = ''' || nBundleid || '''::uuid' 
               END || '
          AND (CASE 
                  WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''ALL'' THEN TRUE 
                  WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''Other'' THEN COALESCE(bd."cFiletype", '''') = ''''
                  ELSE bd."cFiletype" = ' || quote_literal(cFiletype) || ' 
               END)
          AND bd."cStatus" = ''C'' and 
		  coalesce("nBDPid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid
		 ' || cGate || '
          AND NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = bd."nBundleid")
    ), assign AS (
        SELECT distinct bd."nBundledetailid", ba."nBundleid", bd."cFilename" AS "cName", bd."cTab", bd."cExhibitno",bmd."cBundletag",
		sorted_tab,bd.sorted_name,sorted_page,sorted_exhibitno,start_date,sorted_intrestdt,sorted_description,sorted_author,
               bd."cPage", bd."cRefpage", bd."cFilesize", bd."cFiletype", bd."dIntrestDt", bd."cDesc" AS "cDescription", bd."cIsindex",bd."cAuthor",
			   coalesce(ba."cPage",bd."cPage") "cPageRange"
        FROM "BundleDetail" bd    
        JOIN "BDAssignment" ba ON ba."nBundledetailid" = bd."nBundledetailid" AND "nUserid" = ''' || nMasterid || '''::uuid
        LEFT JOIN "BDPermission" bp ON bp."nUserid" = ''' || nMasterid || '''::uuid AND bp."nBundledetailid" = bd."nBundledetailid"
		left join "BundleMaster" bm on ba."nBundleid" = bm."nBundleid"
        left join "BundleMaster" bmd on bmd."nBundleid" = bd."nBundleid"
        WHERE coalesce(bp."nBDPid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid
		AND  
            ba."nSectionid" = ''' || nSectionid || '''::uuid AND ' || 
            CASE WHEN explicit_null THEN 'ba."nBundleid" is null' 
                 WHEN nBundleid IS NULL THEN '1=1' 
                 ELSE 'ba."nBundleid" = ''' || nBundleid || '''::uuid' 
            END || ' 
            AND (CASE 
                    WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''ALL'' THEN TRUE 
                    WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''Other'' THEN COALESCE(bd."cFiletype", '''') = ''''
                    ELSE bd."cFiletype" = ' || quote_literal(cFiletype) || ' 
                END)
            AND bd."cStatus" = ''C''
            AND case when ' || isAdmin ||' then true else 
			coalesce("nBDPid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid
			end ' || cGate || '
            AND NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = bd."nBundleid")
            AND NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = ba."nBundleid")
    ), shared AS (
        SELECT bd."nBundledetailid", ba."nBundleid", bd."cFilename" AS "cName", bd."cTab", bd."cExhibitno",bm."cBundletag",
		sorted_tab,bd.sorted_name,sorted_page,sorted_exhibitno,start_date,sorted_intrestdt,sorted_description,sorted_author,
               bd."cPage", bd."cRefpage", bd."cFilesize", bd."cFiletype", bd."dIntrestDt", bd."cDesc" AS "cDescription", bd."cIsindex",bd."cAuthor",
			   coalesce(ba."cPage",bd."cPage") "cPageRange"
			   
        FROM "BundleDetail" bd    
        LEFT JOIN "BDAssignment" ba ON ba."nBundledetailid" = bd."nBundledetailid" AND ba."nSectionid" = ''' || nSectionid || '''::uuid 
            AND ' || 
            CASE WHEN explicit_null THEN 'coalesce(ba."nBundleid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid' 
                 WHEN nBundleid IS NULL THEN '1=1' 
                 ELSE 'ba."nBundleid" = ''' || nBundleid || '''::uuid' 
            END || ' AND "nUserid" != ''' || nMasterid || '''::uuid
        LEFT JOIN "BDShare" bs ON bs."nBundledetailid" = bd."nBundledetailid" AND bs."nUserid" = ''' || nMasterid || '''::uuid 
            AND bs."nSectionid" = ''' || nSectionid || '''::uuid 
		left join "BundleMaster" bm on ba."nBundleid" = bm."nBundleid"
        WHERE CASE WHEN exists (
            select 1 from "BDShare" bds 
            where bds."nSectionid" = ''' || nSectionid || '''::uuid 
            and bds."nUserid" = ''' || nMasterid || '''::uuid 
            and coalesce(bds."nBundledetailid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid
            and coalesce(bds."nBundleid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid 
            ) 
            then ba."nBundledetailid" = bd."nBundledetailid" 
            WHEN ' || CASE WHEN explicit_null THEN 'true' ELSE 'false' END || ' 
            THEN bs."nBundledetailid" = bd."nBundledetailid" 
            ELSE ' || CASE WHEN nBundleid IS NULL THEN ' ba."nBundledetailid" IS NOT NULL AND ba."nBundleid" IS NULL ' /* 2026-12-16 hotfix: an assignment row in this section must exist (cross-case leak) */  ELSE ' ba."nBundleid" = ''' || nBundleid || '''::uuid ' END || '
            END' || cGate || '
            AND NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = bd."nBundleid")
            AND NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = ba."nBundleid")
            AND NOT EXISTS (SELECT 1 FROM "BDPermission" x WHERE x."nUserid" = ''' || nMasterid || '''::uuid AND x."nBundledetailid" = bd."nBundledetailid")
    ),
	
	 br AS (
        SELECT null::uuid AS "nBundledetailid", b."nBundleid", b."cBundlename" AS "cName", b."cBundletag" AS "cTab", '''' AS "cExhibitno",b."cBundletag",
		sorted_bundletag sorted_tab,b.sorted_name,null::text[] sorted_page,null::text[] sorted_exhibitno,''1901-01-01''::date start_date,null::text[] sorted_intrestdt,null::text[] sorted_description,null::text[] sorted_author
        FROM "BundleMaster" b
        LEFT JOIN "BDShare" bs ON coalesce(bs."nBundledetailid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid and bs."nBundleid" = b."nBundleid" AND bs."nUserid" = ''' || nMasterid || '''::uuid 
            AND bs."nSectionid" = ''' || nSectionid || '''::uuid 
        LEFT JOIN "BMPermission" p ON p."nUserid" = ''' || nMasterid || ''' AND p."nBundleid" = b."nBundleid"
        WHERE b."nSectionid" = ''' || nSectionid || ''' AND '|| case when nBundleid is null then  '
		coalesce(b."nParentBundleid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid'  else (' b."nParentBundleid" = ''' || nBundleid || '''' ) end   || ' AND CASE WHEN exists (
	            select 1 from "BDShare" bds 
	            where bds."nSectionid" = ''' || nSectionid || '''::uuid 
	            and bds."nUserid" = ''' || nMasterid || '''::uuid 
	            and coalesce(bds."nBundledetailid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid
          		 and coalesce(bds."nBundleid",''00000000-0000-0000-0000-000000000000''::uuid) = ''00000000-0000-0000-0000-000000000000''::uuid 
            ) then bs."nBundleid" = b."nBundleid"  else  b."nParentBundleid" is not null end
          AND CASE WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''ALL'' THEN TRUE ELSE FALSE END 
        AND CASE WHEN ' || isAdmin ||' THEN TRUE ELSE 
		"nBMPid" IS NULL END' || cGate || '
        AND NOT EXISTS (SELECT 1 FROM hid WHERE hid."nBundleid" = b."nBundleid")
    ),
	
	cr AS (
        SELECT * FROM ar
        UNION ALL
        SELECT *, NULL AS "cPage", NULL AS "cRefpage", NULL AS "cFilesize", NULL AS "cFiletype", 
               NULL AS "dIntrestDt", NULL AS "cDescription", FALSE AS "cIsindex",'''' "cAuthor",'''' "cPageRange"
        FROM br
        UNION ALL
        SELECT * FROM assign
        UNION ALL
        SELECT * FROM shared
    ), ' || filter_condition || ',
    childOrder AS (
        SELECT ROW_NUMBER() OVER (ORDER BY 		
           CASE ' || quote_literal(cSortby) || '  WHEN ''dIntrestDt'' THEN start_date else null end ' || cSorttype || ',
        CASE ' || quote_literal(cSortby) || '
            WHEN ''cTab'' THEN sorted_tab
            WHEN ''cName'' THEN cr.sorted_name
            WHEN ''cPage'' THEN sorted_page
            WHEN ''cExhibitno'' THEN sorted_exhibitno
            WHEN ''cDesc'' THEN sorted_description
            WHEN ''cAuthor'' THEN sorted_author
            WHEN ''cFiletype'' THEN ARRAY["cFiletype"]::TEXT[]
            ELSE sorted_tab
        END ' || cSorttype || ',cr.sorted_name, cr."nBundledetailid", cr."nBundleid") AS serial, cr.*
        FROM filterdata cr
    ),
    ranges AS (
        SELECT 
            MAX(CASE WHEN ' || 
            CASE WHEN nStarttabid IS NULL THEN 'false' 
                ELSE '"nBundledetailid" = ''' || nStarttabid || '''::uuid' 
            END || ' THEN serial END) AS s_serial,
            MAX(CASE WHEN ' || 
            CASE WHEN nEndtabid IS NULL THEN 'false' 
                ELSE '"nBundledetailid" = ''' || nEndtabid || '''::uuid' 
            END || ' THEN serial END) AS e_serial
        FROM childOrder
    )
    SELECT ranges.s_serial,ranges.e_serial,childOrder."nBundledetailid",childOrder."nBundleid","cName","cTab","cExhibitno",childOrder."cBundletag",
           "cPage","cRefpage","cFilesize", "cFiletype","dIntrestDt","cDescription", "cIsindex","cAuthor","cPageRange",
           CASE WHEN childOrder."nBundledetailid" IS NULL THEN bmc."nFileCountDescendant" ELSE NULL END AS "nFileCountDescendant",
           (count(*) OVER())::int AS "nResultTotal"
    FROM childOrder CROSS JOIN ranges
    LEFT JOIN "BundleMaster" bmc ON bmc."nBundleid" = childOrder."nBundleid"
    WHERE (ranges.s_serial IS NULL OR (case when (ranges.e_serial IS NULL OR ranges.s_serial < ranges.e_serial) then childOrder.serial >= ranges.s_serial else childOrder.serial >= ranges.e_serial end)) AND (ranges.e_serial IS NULL OR (case when (ranges.s_serial IS NULL OR ranges.s_serial < ranges.e_serial) then childOrder.serial <= ranges.e_serial else childOrder.serial <= ranges.s_serial end) )
    ORDER BY serial
    LIMIT ' || perPage || ' OFFSET ' || offsetCount || '
    ';

    raise notice 'sql_query length %', sql_query;
    
    IF sql_query IS NULL THEN
        RAISE EXCEPTION 'SQL query is NULL';
    END IF;

    OPEN ref1 FOR EXECUTE sql_query;
    RETURN NEXT ref1;

END;
$function$;

COMMIT;
