-- =====================================================================================================================
-- ISOLATED TEST STACK — production's bodies of the folder procedures that differ on the isolated copy (2026-12-16).
--
-- The isolated database "etabella" is a 2.0-era copy (2026-09-22). Four procedures the permission matrix calls are
-- older there than on production, or missing. This file puts production's bodies in a scratch database so tests
-- exercise what production runs. Each body is checked after install (md5 of pg_get_functiondef with CR removed, so
-- line endings do not matter); any difference stops the whole script.
--
--   function            production md5_8 (read-only pack 12-16, raw)  source of this copy (raw md5 of the copy = prod)
--   et_bundledetail     5c7fd0b4   live source read on production 2026-12-16 13:06 (xsec-prod-fnsrc-output.txt)
--   et_bundles          6f50b413   live source read on production 2026-12-16 13:06 (xsec-prod-fnsrc-output.txt)
--   et_bundle_search    6c8a9bc3   assets/sql-migrations/2026-06-08_bundle_search_cb_scope.up.sql
--   et_assign_bundles   eaeaed7b   sp-audit/sp/public/et_assign_bundles.sql
-- (The production reads were made by the xsec session on the owner's yes; this file does not read production.)
-- Everything else in the matrix (et_bundledetail_search c44ef437, et_admin_move_bundles 8cac5fc4,
-- et_admin_copy_bundles 92a57f00, ...) is already identical on the isolated copy: see check-prod-parity.sql.
--
-- Scratch databases only (perm_* / etabella_scratch_*): NOT for the shared "etabella", where other sessions test
-- against the old bodies. Re-runnable (CREATE OR REPLACE). Writes no table and no row.
-- =====================================================================================================================
\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF NOT (current_database() LIKE 'etabella\_scratch\_%' OR current_database() LIKE 'perm\_%') THEN
    RAISE EXCEPTION 'Scratch databases only (perm_*, etabella_scratch_*); refused on "%". Nothing was changed.', current_database();
  END IF;
  IF to_regclass('public."BundleMaster"') IS NULL OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'BundleMaster' AND column_name = 'nHierarchyDepth') THEN
    RAISE EXCEPTION 'Run 10-sym-bundle-triggers.sql first (et_bundles / et_bundle_search read its columns). Nothing was changed.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.et_bundledetail(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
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

    sql_query := '
    WITH ar AS (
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
			end 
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
            ELSE ' || CASE WHEN nBundleid IS NULL THEN ' ba."nBundleid" IS NULL '  ELSE ' ba."nBundleid" = ''' || nBundleid || '''::uuid ' END || '
            END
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
		"nBMPid" IS NULL END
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

CREATE OR REPLACE FUNCTION public.et_bundles(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;pageNumber int;offsetCount int;perPage int default 2000;nSectionid uuid;nBundleid uuid;
isAdmin boolean default false;
BEGIN
nMasterid := (parameter ->>'nMasterid')::uuid;
pageNumber := coalesce((parameter ->>'pageNumber')::int, 1);
offsetCount := (pageNumber - 1) * perPage;
nBundleid := coalesce((parameter ->>'nBundleid')::uuid, null);
nSectionid := (parameter ->>'nSectionid')::uuid;

	select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;

OPEN ref1 FOR
with base as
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

CREATE OR REPLACE FUNCTION public.et_bundle_search(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  nMasterid  uuid;
  nSectionid uuid;
  nCaseid    uuid;
  cSearch    text;
  isAdmin    boolean default false;
BEGIN
  nMasterid  := (parameter ->> 'nMasterid')::uuid;
  nSectionid := nullif(parameter ->> 'nSectionid', '')::uuid;
  nCaseid    := nullif(parameter ->> 'nCaseid', '')::uuid;
  cSearch    := btrim(coalesce(parameter ->> 'cSearch', ''));

  SELECT "isAdmin" INTO isAdmin FROM "UserMaster" WHERE "nUserid" = nMasterid;

  OPEN ref1 FOR
  WITH RECURSIVE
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
    WHERE NOT f.is_cycle
      AND f."nBundleid" NOT IN (SELECT "nBundleid" FROM shared_cb WHERE is_root)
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

CREATE OR REPLACE FUNCTION public.et_assign_bundles(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid;
jFolders uuid[];jFiles uuid[];
type text;nBundleid uuid;nSectionid uuid;inserted_ids uuid[];row RECORD;inserted_bids uuid[];
nowDt timestamp := now();
BEGIN
 -- select * from et_copy_bundles('{""nMasterid"":59,""jFolders"":""{}"",""jFiles"":""{328446}"",""nSectionid"":94,""nBundleid"":1342510,""type"":""Copy""}','r');fetch all in ""r""
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
jFolders := parameter ->>'jFolders';
jFiles := parameter ->>'jFiles';
nBundleid := parameter ->>'nBundleid';
nSectionid := NULLIF(parameter ->>'nSectionid','')::uuid;
type := parameter ->>'type';

/*
select * from public.et_assign_bundles ('{"jFolders":"{02a9865d-c796-4942-8299-ac540b80aa14}","jFiles":"{}","nSectionid":"40199979-83f5-451f-934f-447eb2ad4b97","nBundleid":null,"nMasterid":"ba561c55-81f5-4180-8934-2ce6dcaa096c"}','r1');fetch all in "r1";

    SELECT tb."nBundleid", bm."nBundleid"
    FROM temp_bundles tb
    JOIN "BundleMaster" bm ON bm."cBundlename" = (SELECT i."cBundlename" FROM "BundleMaster" i WHERE i."nBundleid" = tb."nBundleid" and i."nParentBundleid" = tb."nParentBundleid" 
	and i."nSectionid" = '613bfeae-c77c-482e-bfc7-7cc6e5923a1d'
	)
    WHERE bm."nSectionid" = '613bfeae-c77c-482e-bfc7-7cc6e5923a1d';
SELECT  * FROM "BundleMaster" i WHERE i."nBundleid" = '9ad327fb-fba6-4616-b445-776e53079973'
-- select * from public.et_assign_bundles ('{"jFolders":"{9ad327fb-fba6-4616-b445-776e53079973}","jFiles":"{}","nSectionid":"613bfeae-c77c-482e-bfc7-7cc6e5923a1d","nBundleid":null,"nMasterid":"7ee7a723-d96d-4d63-81c1-4dc4a2be4699"}','r1');fetch all in "r1";

-- select * from temp_bundles
-- select * from temp_id_mapping
-- select * from temp_bundledetail

*/

if not exists (select * from "SectionMaster" where "nSectionid" = nSectionid and "cFoldertype" in ('CB','CO') )then

open ref for select  -1 as msg,'You can not assign to this Bundle' as value;

else

drop table if exists temp_bundles;
create temp table temp_bundles as 
WITH RECURSIVE ChildHierarchy AS (
    SELECT b1."nBundleid",nBundleid "nParentBundleid"
    FROM "BundleMaster" b1
    WHERE b1."nBundleid" = any (jFolders)
    UNION ALL
    SELECT bm."nBundleid",bm."nParentBundleid"
    FROM "BundleMaster" bm
    INNER JOIN ChildHierarchy ch ON bm."nParentBundleid" = ch."nBundleid"
) select "nBundleid","nParentBundleid" from ChildHierarchy
;
-- select * from "SectionMaster" where "nCaseid" = 22
-- select * from "BundleMaster" where "nSectionid" = 92 and "nBundleid" =1342476
-- select * from "BundleMaster" where "nSectionid" = 92 and "nBundleid" =1342475
-- select * from "BundleMaster" where "nSectionid" = 92 and "nBundleid" =1342475
-- select * from "BundleDetail" where "nSectionid" = 94
-- select * from "BDAttributes" limit 20 where "nBundledetailid" = 528459
-- select * from "BundleDetail" where "nSectionid" = 92 order by 1 desc
-- select * from "BundleMaster" where "nSectionid" = 92 order by 1 desc
-- select now()

drop table if exists temp_bundledetail;
create temp table temp_bundledetail as
select distinct bd."nBundledetailid",bd."cPath"
From temp_bundles t
join "BundleDetail" bd on bd."nBundleid" = t."nBundleid" or bd."nBundledetailid" = any (jFiles);

if not exists (select * from "temp_bundles") then
	insert into temp_bundledetail("nBundledetailid","cPath")
	select distinct bd."nBundledetailid",bd."cPath"
	from "BundleDetail" bd where bd."nBundledetailid" = any (jFiles);
end if;

-- select * from et_copy_bundles ('{""jFolders"":""{1342451}"",""jFiles"":""{}"",""type"":""Copy"",""nSectionid"":92,""nBundleid"":1342475,""nMasterid"":59}','r1');fetch all in ""r1"";

 	DROP TABLE IF EXISTS temp_id_mapping;
    CREATE TEMP TABLE temp_id_mapping (old_id uuid, new_id uuid);

-- select * from "SectionMaster" where "nCaseid" = '134523e3-00e0-410d-bbf5-ea9f7137288f'
    -- Insert root bundles
-- select * from "BundleMaster" bm join temp_id_mapping b on b.new_id = "nBundleid" and "nSectionid" = '79d6f60e-83fe-4446-abf1-6917c8343865' order by sorted_bundletag
	
	
  	INSERT INTO temp_id_mapping (old_id, new_id)
    SELECT tb."nBundleid", bm."nBundleid"
    FROM temp_bundles tb
    JOIN "BundleMaster" bm ON bm."cBundlename" = (
		SELECT i."cBundlename" FROM "BundleMaster" i WHERE i."nBundleid" = tb."nBundleid" and coalesce(i."nParentBundleid",'00000000-0000-0000-0000-000000000000') = coalesce(tb."nParentBundleid",'00000000-0000-0000-0000-000000000000') 
		and i."nSectionid" = nSectionid
	)
    WHERE bm."nSectionid" = nSectionid;

	WITH new_records AS (
    SELECT distinct
        nSectionid "nSectionid",
        bm."cBundlename",
        tb."nParentBundleid",
        bm."cBundletag",
        nowDt AS "dCreateDt",
        tb."nBundleid" AS old_id  -- Capture old_id here from the joined table
    FROM "BundleMaster" bm
    JOIN temp_bundles tb ON tb."nBundleid" = bm."nBundleid"
		WHERE  NOT EXISTS (
            SELECT 1 FROM "BundleMaster" b
            WHERE b."cBundlename" = bm."cBundlename" and coalesce(b."nParentBundleid",'00000000-0000-0000-0000-000000000000') = coalesce(tb."nParentBundleid",'00000000-0000-0000-0000-000000000000')
            AND b."nSectionid" = nSectionid  
        )
),
inserted AS (
    INSERT INTO "BundleMaster" ("nSectionid", "cBundlename", "nParentBundleid", "cBundletag", "dCreateDt", "nCreateId")
    SELECT distinct "nSectionid", "cBundlename", "nParentBundleid", "cBundletag", "dCreateDt", nMasterid
    FROM new_records
    RETURNING "nBundleid" AS new_id, "nSectionid", "cBundlename", "nParentBundleid", "cBundletag", "dCreateDt", "nCreateId" -- Return all details to match later
)
-- Now, join the inserted results back to new_records to get the old_id
INSERT INTO temp_id_mapping (old_id, new_id)
SELECT nr.old_id, i.new_id
FROM inserted i
JOIN new_records nr ON i."nSectionid" = nr."nSectionid" AND i."cBundlename" = nr."cBundlename" AND 
coalesce(i."nParentBundleid",'00000000-0000-0000-0000-000000000000') = coalesce(nr."nParentBundleid",'00000000-0000-0000-0000-000000000000')
 AND i."dCreateDt" = nr."dCreateDt" AND i."nCreateId" = nMasterid;

	raise notice 'nowDt %',nowDt;
	
	 update "BundleMaster" b set "nParentBundleid" = new_id from temp_id_mapping where b."nParentBundleid" = old_id and  "dCreateDt" = nowDt and 
	 coalesce(old_id,'00000000-0000-0000-0000-000000000000') != coalesce(nBundleid,'00000000-0000-0000-0000-000000000000') and b."nSectionid" = nSectionid;
	 	
-- select * from "BDAssignment"
			  insert into "BDAssignment" ("nBundleid","nSectionid","nBundledetailid","cPage","nUserid")
			select distinct coalesce(im.new_id,nBundleid),nSectionid,bd."nBundledetailid","cPage",nMasterid from temp_bundledetail t
			join "BundleDetail" bd on t."nBundledetailid" = bd."nBundledetailid"
		 	left join temp_id_mapping im on im.old_id = bd."nBundleid"
			  WHERE NOT EXISTS (
            SELECT 1 FROM "BundleDetail"
            WHERE "cFilename" = bd."cFilename" and "nBundleid" = coalesce(im.new_id,nBundleid)
            AND "nSectionid" = nSectionid
        );
	
	
	-- select * from temp_id_mapping
  -- DROP TABLE temp_id_mapping;
  
-- DROP TABLE IF EXISTS temp_id_mapping;
-- drop table if exists temp_bundledetail;
-- drop table if exists temp_bundles;
open ref for select 1 as msg,'Assinged' as value;

end if;

 

RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

DO $check$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT x.fn, x.want, md5(replace(pg_get_functiondef(p.oid), E'\r', '')) AS got
      FROM (VALUES ('et_bundledetail',   '7884e80a419082dcbb673df41bfdf646'),
                   ('et_bundles',        '6f50b4138cd304f9e48d13d576439608'),
                   ('et_bundle_search',  '6c8a9bc30380ba16f4bfeb671f9eea1f'),
                   ('et_assign_bundles', 'eaeaed7bcbcf84852016865a5295a2bb')) x(fn, want)
      LEFT JOIN pg_proc p ON p.pronamespace = 'public'::regnamespace AND p.proname = x.fn
  LOOP
    IF r.got IS DISTINCT FROM r.want THEN
      RAISE EXCEPTION 'public.%() is not production''s body (md5 without CR %, want %). Nothing was changed.', r.fn, r.got, r.want;
    END IF;
  END LOOP;
END
$check$;

COMMIT;
