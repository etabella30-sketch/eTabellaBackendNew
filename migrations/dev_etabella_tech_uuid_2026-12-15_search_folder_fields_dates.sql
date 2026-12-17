-- =====================================================================================================================
-- APPLIED on production etabella_tech_uuid 2026-12-15 11:11:05 IST (owner's yes; one transaction, exit 0; md5 before
-- b078fbb3..., after c44ef437...; 18 recorded searches before/after: 16 identical, 2 as intended). Body before kept in FE
-- qa-reports/search-2026-12-15/prod-function-before-2026-12-15.sql. Rollback tested on the isolated stack.
-- Applied first on the isolated test stack (database etabella, 2026-12-15 10:12 IST, and again with (5) the same day; that
-- database also got the production column BundleMaster."nFileCountDescendant", which this body reads).
--
-- Search on the Evidence page and in Admin > Case > Documents (owner, 2026-12-15: "correct the search at both places";
-- findings and plan: FE qa-reports/search-2026-12-15/PLAN.md). One procedure, et_bundledetail_search, gains four
-- things; a call that sends none of the new keys gets today's answer, except (4):
--   (1) jFilter.cLocation 'S' = the folder jFilter.nBundleid and every folder below it, at any depth, same section only
--       (its files, the files assigned into those folders, and the folders below it). 'S' with no folder = 'A'.
--       'T' (the folder's own files) and 'A' (the whole section) are unchanged.
--   (2) cFields (top-level, JSON text): {"cTab","cFilename","cExhibitno","cDesc","cAuthor"} -> each filled one must be
--       contained in that column (case ignored; the exhibit number also without separators: "c228" finds "C-228").
--       Other keys are ignored. Values reach the SQL only through quote_literal / quote_ident. Folders are left out
--       when a field is set (they have none of those fields).
--   (3) dFrom / dTo (top-level, YYYY-MM-DD): the document's date (BundleDetail.start_date) from / to, both included;
--       a document with no date is left out, and so are folders.
--   (5) no cSearch key at all (the page leaves an empty keyword out: a field-only or date-only search) = an empty
--       keyword. It was NULL, which made the whole query NULL ("query string argument of EXECUTE is null"; found by
--       FE e2e 12-search-ui). A call that sends cSearch is unchanged.
--   (4) the All search ("contains", searchName C) also matches the exhibit number without its separators: "P05" finds
--       "P-05", "b5" finds "B-5". This is the one change today's calls see: more matches, never fewer (isolated stack:
--       16 of 18 recorded calls identical; "A3" 59 -> 60 results, "C228" 0 -> 1).
-- Badly formed cFields or dates raise an error ("cFields is not valid" / "dFrom / dTo is not a valid date"); coreapi
-- refuses them before the procedure runs.
--
-- Production body before: md5(pg_get_functiondef) b078fbb32266defa02170c0bab9053df (read 2026-12-15, read only).
-- After: md5 c44ef437711e32ae2b9b5ff09ddf6fe6 (measured on the isolated stack right after this script; check
-- production against it).
-- No table, no row: nothing is written when the script runs. Re-runnable (CREATE OR REPLACE).
-- Refuses to run on any database but etabella_tech_uuid (and the test databases), and on production when the body
-- there is neither the one this was written against nor this script's own.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-15_search_folder_fields_dates_rollback.sql (the body before back; no data touched). Roll back coreapi and the front end with it.
-- Test (isolated stack, rolled back): dev_etabella_tech_uuid_2026-12-15_search_folder_fields_dates_test.sql.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF current_database() = 'etabella_tech_uuid' AND (SELECT md5(pg_get_functiondef(p.oid)) FROM pg_proc p
       WHERE p.proname = 'et_bundledetail_search' AND p.pronamespace = 'public'::regnamespace) NOT IN ('b078fbb32266defa02170c0bab9053df', 'c44ef437711e32ae2b9b5ff09ddf6fe6') THEN
    RAISE EXCEPTION 'et_bundledetail_search is not the body this script was written against; nothing changed.';
  END IF;
END
$guard$;

BEGIN;

CREATE OR REPLACE FUNCTION public.et_bundledetail_search(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;pageNumber  int;offsetCount  int;perPage int default 30;nSectionid uuid;nBundleid uuid;last_nBundledetailid uuid;cFiletype text;
cSortby text;cSorttype text;
    sql_query text;cSearch text;
contentType text;searchName text;
start_date date;end_date date;

jFTypes jsonb default '[]'::jsonb;
jFilter jsonb default '[]'::jsonb;
jIssues jsonb;jImpact jsonb;jRelevance jsonb;jMarkup jsonb;
cLocation text;

	jFileFilter jsonb default '[]'::jsonb;
	filter_string text;filter_condition text;
searchedBundles jsonb;
-- 2026-12-15 search: 'S' = the folder and every folder below it; cFields = every Advanced Search field;
-- dFrom / dTo = the date range; an exhibit number matches without its separators in the All search too.
scopeIds uuid[];cScope text := '''{}''::uuid[]';cExtra text := '';cFolderCond text := '';cExhCond text := '';
jFields jsonb;cFieldKey text;cFieldVal text;cFieldNorm text;cExhNorm text;dFrom date;dTo date;
BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','00000000-0000-0000-0000-000000000000')::uuid;
pageNumber := coalesce( (parameter ->>'pageNumber')::int ,1);
offsetCount := (pageNumber - 1) * perPage;
nBundleid := NULLIF(parameter ->>'nBundleid','00000000-0000-0000-0000-000000000000')::uuid;
nSectionid := NULLIF(parameter ->>'nSectionid','00000000-0000-0000-0000-000000000000')::uuid;
last_nBundledetailid := NULLIF(parameter ->>'last_nBundledetailid','')::uuid;
cFiletype :=parameter ->>'cFiletype';
cSortby :=(parameter ->>'cSortby');
cSorttype :=coalesce((parameter ->>'cSorttype'),'ASC');

-- cSortby := case cSortby when 'cBundletag'  then 'cTab' when  'cTab' then 'similarity' else cSortby end;
cSearch := coalesce(trim(parameter ->>'cSearch'), '');

searchName:= parameter ->>'searchName';
contentType:= coalesce(parameter ->>'contentType','All');
cSorttype = case cSortby when 'similarity' then 'DESC' else cSorttype end;
-- sec 2026-09-23: cSorttype is spliced unquoted into ORDER BY - only ASC / DESC reach the SQL
cSorttype := case when upper(btrim(cSorttype, E' \t\r\n')) = 'DESC' then 'DESC' else 'ASC' end;
jFilter := coalesce((parameter->>'jFilter')::jsonb,'[]'::jsonb);

	jFTypes := coalesce((jFilter->>'jFTypes')::jsonb,'[]'::jsonb);	
	jIssues := coalesce((jFilter->>'jIssues')::jsonb,'[]'::jsonb);
	jImpact := coalesce((jFilter->>'jImpact')::jsonb,'[]'::jsonb);
	jRelevance := coalesce((jFilter->>'jRelevance')::jsonb,'[]'::jsonb);
	jMarkup := coalesce((jFilter->>'jMarkup')::jsonb,'[]'::jsonb);
	cLocation:= coalesce((jFilter->>'cLocation'),'')::text;
	
	jFileFilter := coalesce((jFilter->>'fileFilter')::jsonb,'[]'::jsonb);
				
	nBundleid := coalesce((jFilter->>'nBundleid')::uuid,'00000000-0000-0000-0000-000000000000')::uuid;
	searchedBundles := coalesce((jFilter->>'searchedBundles')::jsonb,'[]'::jsonb);
	if(cLocation = 'T' and coalesce(nBundleid,'00000000-0000-0000-0000-000000000000')::uuid = '00000000-0000-0000-0000-000000000000'::UUID) then 
		cLocation = 'A';
	end if;
	if(jsonb_array_length(searchedBundles) > 0 ) then
		 select t into searchedBundles from public.et_bundles_ids(parameter,searchedBundles::json) t;
	end if;
	
	searchedBundles := coalesce(searchedBundles::jsonb,'[]'::jsonb);
	raise notice 'searchedBundles %',searchedBundles;

--/*
 -- if(cFiletype !='ALL') then 
cSearch := REPLACE(cSearch, '''', '''''');
contentType:=  case contentType when 'undefined'  then 'All' else contentType end;
-- contentType:=  case contentType when 'cBundletag'  then 'cTab' else contentType end;
contentType:= case contentType when 'cName' then 'cFilename' when 'cDescription' then 'cDesc' else contentType end;
 
 	BEGIN
	 	select t.start_date,t.end_date into start_date,end_date from  try_convert_to_dates(cSearch) t;
		end_date = case when start_date is not null and end_date is null then start_date else end_date end;
	EXCEPTION WHEN OTHERS THEN
            start_date := NULL;
            end_date := NULL;
	END;

	-- 2026-12-15: 'S' = the folder and every folder below it (same section only)
	IF cLocation = 'S' THEN
		IF coalesce(nBundleid,'00000000-0000-0000-0000-000000000000'::uuid) = '00000000-0000-0000-0000-000000000000'::uuid THEN
			cLocation := 'A';
		ELSE
			WITH RECURSIVE t AS (
				SELECT b."nBundleid" FROM "BundleMaster" b WHERE b."nBundleid" = nBundleid AND b."nSectionid" = nSectionid
				UNION
				SELECT c."nBundleid" FROM "BundleMaster" c JOIN t ON c."nParentBundleid" = t."nBundleid" WHERE c."nSectionid" = nSectionid
			) SELECT coalesce(array_agg(t."nBundleid"), '{}'::uuid[]) INTO scopeIds FROM t;
			cScope := quote_literal(scopeIds::text) || '::uuid[]';
		END IF;
	END IF;

	-- 2026-12-15: an exhibit number matches without its separators (P05 finds P-05) in the All search
	cExhNorm := regexp_replace(lower(coalesce(trim(parameter ->>'cSearch'),'')),'[^a-z0-9]','','g');
	IF cExhNorm <> '' THEN
		cExhCond := ' or regexp_replace(LOWER(COALESCE(bd."cExhibitno", '''')),''[^a-z0-9]'','''',''g'') LIKE ' || quote_literal('%' || cExhNorm || '%');
	END IF;

	-- 2026-12-15: every Advanced Search field must match (contains, case ignored); folders are left out then
	BEGIN
		jFields := NULLIF(trim(coalesce(parameter ->>'cFields','')),'')::jsonb;
	EXCEPTION WHEN OTHERS THEN
		RAISE EXCEPTION 'cFields is not valid';
	END;
	IF jsonb_typeof(jFields) = 'object' THEN
		FOR cFieldKey, cFieldVal IN SELECT f.key, trim(f.value) FROM jsonb_each_text(jFields) f LOOP
			CONTINUE WHEN coalesce(cFieldVal,'') = '';
			IF cFieldKey = 'cExhibitno' THEN
				cFieldNorm := regexp_replace(lower(cFieldVal),'[^a-z0-9]','','g');
				IF cFieldNorm <> '' THEN
					cExtra := cExtra || ' AND position(' || quote_literal(cFieldNorm) || ' in regexp_replace(lower(coalesce(bd."cExhibitno",'''')),''[^a-z0-9]'','''',''g'')) > 0';
				ELSE
					cExtra := cExtra || ' AND position(' || quote_literal(lower(cFieldVal)) || ' in lower(coalesce(bd."cExhibitno",''''))) > 0';
				END IF;
				cFolderCond := ' AND false';
			ELSIF cFieldKey IN ('cTab','cFilename','cDesc','cAuthor') THEN
				cExtra := cExtra || ' AND position(' || quote_literal(lower(cFieldVal)) || ' in lower(coalesce(bd.' || quote_ident(cFieldKey) || ',''''))) > 0';
				cFolderCond := ' AND false';
			END IF;
		END LOOP;
	END IF;

	-- 2026-12-15: the date range (the document's date; a document with no date is left out); folders are left out then
	BEGIN
		dFrom := NULLIF(trim(coalesce(parameter ->>'dFrom','')),'')::date;
		dTo := NULLIF(trim(coalesce(parameter ->>'dTo','')),'')::date;
	EXCEPTION WHEN OTHERS THEN
		RAISE EXCEPTION 'dFrom / dTo is not a valid date';
	END;
	IF dFrom IS NOT NULL THEN
		cExtra := cExtra || ' AND bd.start_date >= ' || quote_literal(dFrom::text) || '::date';
		cFolderCond := ' AND false';
	END IF;
	IF dTo IS NOT NULL THEN
		cExtra := cExtra || ' AND bd.start_date <= ' || quote_literal(dTo::text) || '::date';
		cFolderCond := ' AND false';
	END IF;

	
	
 -- end if;

		
	filter_string := (select filter_whereclause_2(jFileFilter,'FILES'));	
	
	IF jsonb_array_length(jFileFilter::jsonb) > 0 THEN
	    filter_condition := ' incomming_links AS (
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
					(f."nUserid" = ''' || nMasterid || '''::uuid or bt."nUserid" = ''' || nMasterid || '''::uuid  or idl."nUserid" = ''' || nMasterid || '''::uuid or ifs."nBundledetailid" = cr."nBundledetailid" or (' || jsonb_array_length(jFileFilter) || ' = 1  and '|| quote_literal((jFileFilter[0]->>'name')) || ' = ''DATE'' ))
					
                    group by cr."nBundledetailid"
                ), filterdata AS (
	        SELECT cr.* 
	          FROM cr1 cr
			  left join "BDContacts" bc on bc."nBundledetailid" = cr."nBundledetailid" and bc."nUserid" = '''|| nMasterid ||'''
	          CROSS JOIN filter
	         WHERE filter."nBundledetailid" = cr."nBundledetailid"
	    )
	    ';
	ELSE
	    filter_condition := 'filterdata AS (
	        SELECT cr.* 
	          FROM cr1 cr
	    )
	    ';
	END IF;

 
-- select * from "BundleDetail" limit 20
	raise notice 'Filter % ,filter_condition %',filter_string,filter_condition;

 raise notice 'Start date % - end date %',start_date,end_date;
 
 sql_query := '
 	
    with tsquery as (select to_tsquery( array_to_string( ARRAY(
      SELECT lower(trim(word)) || '':*'' FROM unnest( string_to_array(regexp_replace('''|| cSearch::text ||''',''[^a-zA-Z0-9]+'','' '',''g''),'' '')) AS word WHERE length(trim(word)) > 0),'' & '')) ts
),  ar AS (
        SELECT bd."nBundledetailid", bd."nBundleid", bd."cFilename" AS "cName", bd."cTab", bd."cExhibitno"
		,bm."cBundletag",sorted_tab,bd.sorted_name,sorted_page,sorted_exhibitno,sorted_intrestdt,sorted_description,sorted_author,bd.start_date
		,(case when 
		(LOWER(COALESCE(bd."cTab", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') or LOWER(bd."cFilename")   ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') or LOWER(COALESCE(bd."cExhibitno", ''''))   ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') or LOWER(COALESCE(bd."cDesc", ''''))   ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') or LOWER(COALESCE(bd."cAuthor", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'')) 
		then 0 when 
		tsv_filename @@ tsquery.ts or tsv_tab @@ tsquery.ts or tsv_exhibit @@ tsquery.ts or tsv_desc @@ tsquery.ts or tsv_author @@ tsquery.ts  
		then 0.01 else 0.1 end) similarity,
               bd."cPage", bd."cRefpage", bd."cFilesize", bd."cFiletype", bd."dIntrestDt", bd."cDesc" AS "cDescription",bd."cAuthor",bd."cPage" "cPageRange"
			   
        FROM "BundleDetail" bd	
        LEFT JOIN "BDPermission" bp ON bp."nUserid" = ''' || nMasterid || ''' AND bp."nBundledetailid" = bd."nBundledetailid"
		left join "BundleMaster" bm on bd."nBundleid" = bm."nBundleid"
		cross join tsquery
        WHERE bd."nSectionid" = ''' || nSectionid || ''' AND case when ' || quote_literal(cLocation) || ' =  ''T''  then bd."nBundleid" = ''' || nBundleid || ''' when ' || quote_literal(cLocation) || ' = ''S'' then bd."nBundleid" = any(' || cScope || ') else true end
		and case when jsonb_array_length(' || quote_literal(jFTypes) || '::jsonb) > 0 then ' || quote_literal(jFTypes) || '::jsonb @> to_jsonb("cFiletype") else true end
          AND (CASE 
                  WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''ALL'' THEN TRUE 
                  WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''Other'' THEN COALESCE(bd."cFiletype", '''') = ''''
                  ELSE bd."cFiletype" = ' || quote_literal(cFiletype) || ' 
               END)
          AND bd."cStatus" = ''C'' ' || cExtra || '
		   
		 AND (  case when ' || quote_literal(contentType) || ' = ''All'' then (case '|| quote_literal(searchName::text) ||' when ''S'' then
             LOWER(bd."cFilename") ILIKE  LOWER(''' || cSearch::text || ''') || ''%'' 
			  OR LOWER(bd."cTab") ILIKE  LOWER(''' || cSearch::text || ''') || ''%'' 
			  OR LOWER(bd."cExhibitno") ILIKE LOWER(''' || cSearch::text || ''') || ''%''
			  OR LOWER(bd."cDesc") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''
			  OR LOWER(bd."cAuthor") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''
			  OR LOWER(bd."dIntrestDt") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''		      
		   when ''E'' then 
		     trim(LOWER(bd."cFilename")) = trim(LOWER(''' || cSearch::text || ''')) 
			  OR LOWER(bd."cTab") = trim(LOWER(''' || cSearch::text || '''))
			  OR LOWER(bd."cExhibitno") = trim(LOWER(''' || cSearch::text || '''))
			  OR LOWER(bd."cDesc") = trim(LOWER(''' || cSearch::text || '''))
			  OR LOWER(bd."cAuthor") = trim(LOWER(''' || cSearch::text || '''))
			  OR LOWER(bd."dIntrestDt") = trim(LOWER(''' || cSearch::text || '''))
			   else 
					 ( 
   ((tsv_tab @@ tsquery.ts ) OR (tsv_filename @@ tsquery.ts ) OR (tsv_exhibit @@ tsquery.ts ) OR (tsv_desc @@ tsquery.ts ) OR (tsv_author @@ tsquery.ts ))
   
   or                 LOWER(COALESCE(bd."cTab", '''')) || '' '' || LOWER(bd."cFilename") || '' '' || LOWER(COALESCE(bd."cExhibitno", '''')) || '' '' || LOWER(COALESCE(bd."cDesc", '''')) || '' '' || LOWER(COALESCE(bd."cAuthor", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') ' || cExhCond || '
	 ) 
		   
		   
		   end )
		   
else
		  ( case '|| quote_literal(searchName::text) ||' when ''S'' then
		   ( case when  ' || quote_literal(contentType) || ' != ''cBundletag'' then 
             LOWER(bd.'|| quote_ident(case when contentType ='All' or contentType = 'cBundletag' then 'cFilename'  else contentType end) ||') ILIKE  LOWER(''' || cSearch::text || ''') || ''%''  
			 else 
			   LOWER(bm."cBundletag") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''  
			 end)
		   when ''E''  then 
		    ( case when  ' || quote_literal(contentType) || ' != ''cBundletag'' then 
		     trim(LOWER(bd.'|| quote_ident(case when contentType ='All' or contentType = 'cBundletag' then 'cFilename' else contentType end) ||')) = trim(LOWER(''' || cSearch::text || '''))
else
 trim(LOWER(bm."cBundletag")) = trim(LOWER(''' || cSearch::text || '''))
end)
			 
			   else 
			  (
CASE ' || quote_literal(contentType) ||' 
    WHEN ''cTab'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cTab") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cTab") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
                tsv_tab @@ tsquery.ts
				or
                LOWER(COALESCE(bd."cTab", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
    WHEN ''cFilename'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cFilename") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cFilename") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
              
				tsv_filename @@ tsquery.ts
				or
                LOWER(COALESCE(bd."cFilename", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
    WHEN ''cExhibitno'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cExhibitno") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cExhibitno") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
			tsv_exhibit @@ tsquery.ts
				or
                regexp_replace(LOWER(COALESCE(bd."cExhibitno", '''')),''[^a-z0-9]'','''',''g'')   ILIKE (''%'' ||  regexp_replace(TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')),''[^a-z0-9]'','''',''g'') || ''%'')
        END
    WHEN ''cDesc'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cDesc") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cDesc") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
			tsv_desc @@ tsquery.ts
				or
                LOWER(COALESCE(bd."cDesc", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
    WHEN ''cAuthor'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cAuthor") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cAuthor") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
			tsv_author @@ tsquery.ts
				or
                LOWER(COALESCE(bd."cAuthor", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
		when ''cBundletag'' then 
			 CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bm."cBundletag") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bm."cBundletag") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
			tsv_bundletag @@ tsquery.ts
				or
                LOWER(COALESCE(bm."cBundletag", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
    ELSE TRUE -- fallback
END
						)
		   end)
		   

end
		 
		   
  or 
  (case when  (('|| quote_literal(contentType) ||' = ''All'' or '|| quote_literal(contentType) ||' = ''dIntrestDt'') and '|| quote_literal(searchName::text) ||'  = ''C''  ) and ''' || coalesce(start_date::text,'') || ''' !='''' and COALESCE(bd."start_date"::text, '''') != '''' then 
 coalesce(bd."start_date",''1001-01-02'')::date >= '''|| coalesce(start_date::text,'1001-01-01') ||'''::date and bd."end_date"::date <=coalesce('''|| coalesce(end_date,'1001-01-02') ||''',''1001-01-01'')::date else false end 
              ) 
              )
    ),assign as(
select bd."nBundledetailid", ba."nBundleid", bd."cFilename" AS "cName", bd."cTab", bd."cExhibitno"
,bmd."cBundletag",sorted_tab,bd.sorted_name,sorted_page,sorted_exhibitno,sorted_intrestdt,sorted_description,sorted_author,bd.start_date,
(case when 
		(LOWER(COALESCE(bd."cTab", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') or LOWER(bd."cFilename")   ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') or LOWER(COALESCE(bd."cExhibitno", ''''))   ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') or LOWER(COALESCE(bd."cDesc", ''''))   ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') or LOWER(COALESCE(bd."cAuthor", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'')) 
		then 0 when 
		tsv_filename @@ tsquery.ts or tsv_tab @@ tsquery.ts or tsv_exhibit @@ tsquery.ts or tsv_desc @@ tsquery.ts or tsv_author @@ tsquery.ts  
		then 0.01 else 0.1 end) similarity,
               bd."cPage", bd."cRefpage", bd."cFilesize", bd."cFiletype", bd."dIntrestDt", bd."cDesc" AS "cDescription" ,bd."cAuthor",coalesce(ba."cPage",bd."cPage") "cPageRange"
from "BundleDetail" bd	
join "BDAssignment" ba on ba."nBundledetailid" = bd."nBundledetailid"
left join "BDPermission" bp on bp."nUserid" = ''' || nMasterid || ''' and bp."nBundledetailid"  = bd."nBundledetailid"
left join "BundleMaster" bm on bd."nBundleid" = ba."nBundleid"
left join "BundleMaster" bmd on bmd."nBundleid" = bd."nBundleid"
cross join tsquery
where bp."nBDPid" is null and  
	ba."nSectionid" = ''' || nSectionid || ''' and  case when ' || quote_literal(cLocation) || ' =  ''T'' then coalesce(ba."nBundleid",''00000000-0000-0000-0000-000000000000'') = ''' || nBundleid || ''' when ' || quote_literal(cLocation) || ' = ''S'' then ba."nBundleid" = any(' || cScope || ') else true end  AND (CASE 
                  WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''ALL'' THEN TRUE 
                  WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''Other'' THEN COALESCE(bd."cFiletype", '''') = ''''
                  ELSE bd."cFiletype" = ' || quote_literal(cFiletype) || ' 
               END)
          AND bd."cStatus" = ''C'' ' || cExtra || '
	   AND ( case when ' || quote_literal(contentType) || ' = ''All'' then (case '|| quote_literal(searchName::text) ||' when ''S'' then
             LOWER(bd."cFilename") ILIKE  LOWER(''' || cSearch::text || ''') || ''%'' 
			  OR LOWER(bd."cTab") ILIKE  LOWER(''' || cSearch::text || ''') || ''%'' 
			  OR LOWER(bd."cExhibitno") ILIKE LOWER(''' || cSearch::text || ''') || ''%''
			  OR LOWER(bd."cDesc") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''
			  OR LOWER(bd."cAuthor") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''
			  OR LOWER(bd."dIntrestDt") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''		      
		   when ''E'' then 
		     trim(LOWER(bd."cFilename")) = trim(LOWER(''' || cSearch::text || ''')) 
			  OR LOWER(bd."cTab") = trim(LOWER(''' || cSearch::text || '''))
			  OR LOWER(bd."cExhibitno") = trim(LOWER(''' || cSearch::text || '''))
			  OR LOWER(bd."cDesc") = trim(LOWER(''' || cSearch::text || '''))
			  OR LOWER(bd."cAuthor") = trim(LOWER(''' || cSearch::text || '''))
			  OR LOWER(bd."dIntrestDt") = trim(LOWER(''' || cSearch::text || '''))
			   else 
					 ( 
   ((tsv_tab @@ tsquery.ts ) OR (tsv_filename @@ tsquery.ts ) OR (tsv_exhibit @@ tsquery.ts ) OR (tsv_desc @@ tsquery.ts ) OR (tsv_author @@ tsquery.ts ))
   
   or                 LOWER(COALESCE(bd."cTab", '''')) || '' '' || LOWER(bd."cFilename") || '' '' || LOWER(COALESCE(bd."cExhibitno", '''')) || '' '' || LOWER(COALESCE(bd."cDesc", '''')) || '' '' || LOWER(COALESCE(bd."cAuthor", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') ' || cExhCond || '
	 ) 
		   
		   
		   end )
		   
else
		  ( case '|| quote_literal(searchName::text) ||' when ''S'' then
		   ( case when  ' || quote_literal(contentType) || ' != ''cBundletag'' then 
             LOWER(bd.'|| quote_ident(case when contentType ='All' or contentType = 'cBundletag' then 'cFilename'  else contentType end) ||') ILIKE  LOWER(''' || cSearch::text || ''') || ''%''  
			 else 
			   LOWER(bm."cBundletag") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''  
			 end)
		   when ''E''  then 
		    ( case when  ' || quote_literal(contentType) || ' != ''cBundletag'' then 
		     trim(LOWER(bd.'|| quote_ident(case when contentType ='All' or contentType = 'cBundletag' then 'cFilename' else contentType end) ||')) = trim(LOWER(''' || cSearch::text || '''))
else
 trim(LOWER(bm."cBundletag")) = trim(LOWER(''' || cSearch::text || '''))
end)
			 
			   else 
			  (
CASE ' || quote_literal(contentType) ||' 
    WHEN ''cTab'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cTab") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cTab") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
                tsv_tab @@ tsquery.ts
				or
                LOWER(COALESCE(bd."cTab", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
    WHEN ''cFilename'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cFilename") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cFilename") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
              
				tsv_filename @@ tsquery.ts
				or
                LOWER(COALESCE(bd."cFilename", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
    WHEN ''cExhibitno'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cExhibitno") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cExhibitno") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
			tsv_exhibit @@ tsquery.ts
				or
                regexp_replace(LOWER(COALESCE(bd."cExhibitno", '''')),''[^a-z0-9]'','''',''g'')   ILIKE (''%'' ||  regexp_replace(TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')),''[^a-z0-9]'','''',''g'') || ''%'')
        END
    WHEN ''cDesc'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cDesc") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cDesc") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
			tsv_desc @@ tsquery.ts
				or
                LOWER(COALESCE(bd."cDesc", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
    WHEN ''cAuthor'' THEN
        CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bd."cAuthor") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bd."cAuthor") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
			tsv_author @@ tsquery.ts
				or
                LOWER(COALESCE(bd."cAuthor", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
		when ''cBundletag'' then 
			 CASE '|| quote_literal(searchName) ||'
            WHEN ''S'' THEN LOWER(bm."cBundletag") LIKE LOWER('''|| coalesce(cSearch::text,'') ||''') || ''%''
            WHEN ''E'' THEN LOWER(bm."cBundletag") = TRIM(LOWER('''|| coalesce(cSearch::text,'') ||'''))
            ELSE
			bm.tsv_bundletag @@ tsquery.ts
				or
                LOWER(COALESCE(bm."cBundletag", ''''))   ILIKE (''%'' ||  TRIM(LOWER('''|| coalesce(cSearch::text,'') ||''')) || ''%'')
        END
    ELSE TRUE -- fallback
END
						)
		   end)
		   

end
		 
		   
  or 
  (case when  (('|| quote_literal(contentType) ||' = ''All'' or '|| quote_literal(contentType) ||' = ''dIntrestDt'') and '|| quote_literal(searchName::text) ||'  = ''C''  ) and ''' || coalesce(start_date::text,'') || ''' !='''' and COALESCE(bd."start_date"::text, '''') != '''' then 
 coalesce(bd."start_date",''1001-01-02'')::date >= '''|| coalesce(start_date::text,'1001-01-01') ||'''::date and bd."end_date"::date <=coalesce('''|| coalesce(end_date,'1001-01-02') ||''',''1001-01-01'')::date else false end 
              ) 
              )
),
    br AS (
        SELECT NULL::UUID AS "nBundledetailid", b."nBundleid", b."cBundlename" AS "cName", b."cBundlename" AS "cTab", '''' AS "cExhibitno",b."cBundletag",
		sorted_bundletag sorted_tab,b.sorted_name,null::text[] sorted_page,null::text[] sorted_exhibitno,null::text[] sorted_intrestdt,null::text[] sorted_description,null::text[] sorted_author,null::date start_date,
		case when (LOWER(COALESCE("cBundlename", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'') ) then 0 when 
		tsv_bundlename @@ tsquery.ts then 0.01 else similarity("cBundlename", ''' || cSearch::text || ''') end similarity
        FROM "BundleMaster" b
        LEFT JOIN "BMPermission" p ON p."nUserid" = ''' || nMasterid || ''' AND p."nBundleid" = b."nBundleid"
	cross join tsquery
        WHERE  b."nSectionid" = ''' || nSectionid || ''' AND  coalesce(b."nParentBundleid",''00000000-0000-0000-0000-000000000000''::uuid) != ''00000000-0000-0000-0000-000000000000''::uuid  AND 
		(case when ' || quote_literal(cLocation) || ' =  ''T'' then coalesce(b."nParentBundleid",''00000000-0000-0000-0000-000000000000''::uuid) = ''' || nBundleid || ''' when ' || quote_literal(cLocation) || ' = ''S'' then b."nParentBundleid" = any(' || cScope || ') else true end		
		)
          AND CASE WHEN COALESCE(' || quote_literal(cFiletype) || ', ''ALL'') = ''ALL'' THEN TRUE ELSE FALSE END ' || cFolderCond || ' 
		 and case when jsonb_array_length(' || quote_literal(jFTypes) || '::jsonb) > 0 then ' || quote_literal(jFTypes) || '::jsonb @> to_jsonb(''FOLDER''::text) else true end
		    AND 
		   ((case '|| quote_literal(searchName::text) ||' when ''S'' then
             LOWER("cBundlename") ILIKE  LOWER(''' || cSearch::text || ''') || ''%''		      
		   when ''E'' then 
		     trim(LOWER("cBundlename")) = trim(LOWER(''' || cSearch::text || ''')) 
		   else 
			(case when ' || quote_literal(contentType) || ' = ''All'' OR ' || quote_literal(contentType) || ' = ''cFilename'' then
				(tsv_bundlename @@ tsquery.ts
				  or LOWER(COALESCE("cBundlename", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'')
				 ) 
				 when ' || quote_literal(contentType) || ' = ''cBundletag'' then 
					 	(tsv_bundletag @@ tsquery.ts
					  or
	       			  LOWER(COALESCE("cBundletag", ''''))  ILIKE (''%'' ||  LOWER(''' || cSearch::text || ''') || ''%'')
		 				) 
				else false end)
		   end) 
		   
		   or  (case when jsonb_array_length(' || quote_literal(searchedBundles) || '::jsonb) > 0 then ' || quote_literal(searchedBundles) || '::jsonb @> to_jsonb(b."nBundleid") else false end)
		   )
		   
    ),
    cr AS (
        SELECT * FROM ar
        UNION ALL
		select *,null as "cPage",null as "cRefpage",null as "cFilesize",null as  "cFiletype",null "dIntrestDt",null "cDescription",'''' "cAuthor",'''' "cPageRange"
        FROM br
	 UNION ALL
		select *
        FROM assign
    ), fct as (
        SELECT f."nFSid", f."nBundledetailid", i."nIssueid", i."nImpactid", i."nRelevanceid", f."cFType"
        FROM "FactMaster" f
        JOIN "FMIssue" i ON i."nFSid" = f."nFSid"
        JOIN cr ON cr."nBundledetailid" = f."nBundledetailid"
        WHERE f."nUserid" = ''' || nMasterid ||'''
          AND (
			(case when jsonb_array_length(coalesce('|| quote_literal(jIssues) ||',''[]''::jsonb)) > 0 then 
            coalesce('|| quote_literal(jIssues) ||',''[]''::jsonb) @> to_jsonb(i."nIssueid") else true end)
			and 
			(case when jsonb_array_length(coalesce('|| quote_literal(jMarkup) ||',''[]''::jsonb)) > 0 then 
            coalesce('|| quote_literal(jMarkup) ||',''[]''::jsonb) @> to_jsonb(ARRAY[f."cFType"]) else true end) and
			case when  (jsonb_array_length(coalesce('|| quote_literal(jMarkup) ||',''[]''::jsonb)) >0) then  coalesce('|| quote_literal(jMarkup) ||',''[]''::jsonb)  @> to_jsonb(ARRAY[f."cFType"]) else true end 
and case when ( jsonb_array_length(coalesce('|| quote_literal(jImpact) ||',''[]''::jsonb))  >0) then coalesce('|| quote_literal(jImpact) ||',''[]''::jsonb) @> to_jsonb(i."nImpactid") else true end and case when (jsonb_array_length(coalesce(' || quote_literal(jRelevance) ||',''[]''::jsonb)) > 0) then coalesce(' || quote_literal(jRelevance) ||',''[]''::jsonb) @> to_jsonb(i."nRelevanceid") else true end

          )
    ),doc as (
		select d."nDocid",d."nBundledetailid" 
		From "DocMaster" d 
		join cr on cr."nBundledetailid" = d."nBundledetailid"
		where "nUserid" = '''|| nMasterid ||'''  and coalesce('|| quote_literal(jMarkup) ||',''[]''::jsonb) @> to_jsonb(ARRAY[''D''])
	),web as (
		select w."nWebid",w."nBundledetailid" 
		From "WebMaster" w 
		join cr on cr."nBundledetailid" = w."nBundledetailid"
		where "nUserid" = '''|| nMasterid ||'''  and coalesce('|| quote_literal(jMarkup) ||',''[]''::jsonb) @> to_jsonb(ARRAY[''W''])
	),cr1 AS (
        SELECT distinct cr.*
		,case when total_flink > 0 then true else false end flink
		,case when total_web > 0 then true else false end web 
		,case when total_doc > 0 then true else false end doc
		,case when total_fact > 0 then true else false end fact FROM cr
		
		left join fct f on f."nBundledetailid" = cr."nBundledetailid"
		left join doc d on d."nBundledetailid" = cr."nBundledetailid"
		left join web w on w."nBundledetailid" = cr."nBundledetailid"
		left join file_links fl on fl."nBundledetailid" = cr."nBundledetailid" and fl."nUserid" = '''|| nMasterid ||'''
		
			  where (case when (('|| jsonb_array_length(jIssues) ||' > 0 or '|| jsonb_array_length(coalesce(jImpact,'[]'::jsonb)) ||' >0 or '|| jsonb_array_length(coalesce(jRelevance,'[]'::jsonb)) ||' > 0 or (' || jsonb_array_length(coalesce(jMarkup,'[]'::jsonb)) ||' > 0 and coalesce('|| quote_literal(jMarkup) ||',''[]''::jsonb) @> to_jsonb(ARRAY[''F'',''QF'']) ))) or  ((' || jsonb_array_length(coalesce(jMarkup,'[]'::jsonb)) ||' > 0 and coalesce('|| quote_literal(jMarkup) ||',''[]''::jsonb) @> to_jsonb(ARRAY[''D'']) )) or ( (' || jsonb_array_length(coalesce(jMarkup,'[]'::jsonb)) ||' > 0 and coalesce(' || quote_literal(jMarkup) ||',''[]''::jsonb) @> to_jsonb(ARRAY[''W'']) ))  then coalesce(f."nBundledetailid",''00000000-0000-0000-0000-000000000000''::uuid) != ''00000000-0000-0000-0000-000000000000''::uuid or coalesce(d."nBundledetailid",''00000000-0000-0000-0000-000000000000''::uuid) !=  ''00000000-0000-0000-0000-000000000000''::uuid or coalesce(w."nBundledetailid",''00000000-0000-0000-0000-000000000000''::uuid) !=  ''00000000-0000-0000-0000-000000000000''::uuid else true end)
			
	),' || filter_condition ||' ,
    childOrder AS ( 
        SELECT ROW_NUMBER() OVER (ORDER BY 
        case when similarity = 0 then similarity else 1 end ,CASE ' || quote_literal(cSortby) || '
            WHEN ''cTab'' THEN sorted_tab
            WHEN ''cName'' THEN cr.sorted_name
            WHEN ''cPage'' THEN sorted_page
            WHEN ''cExhibitno'' THEN sorted_exhibitno
            WHEN ''dIntrestDt'' THEN sorted_intrestdt
            WHEN ''cDescription'' THEN sorted_description
            WHEN ''cAuthor'' THEN sorted_author
            WHEN ''cFiletype'' THEN ARRAY["cFiletype"]::TEXT[]
            ELSE sorted_tab
        END ' || cSorttype || ',sorted_tab ' || cSorttype || ',cr.sorted_name,' || quote_ident(case when contentType = 'All' then  'cTab' when  contentType = 'cFilename' then 'cName' when contentType = 'cDesc' then 'cDescription' else  contentType end) || ', cr."nBundledetailid", cr."nBundleid") AS serial, cr.*
        FROM filterdata cr
    )
        SELECT serial, childOrder."nBundledetailid",childOrder."nBundleid","cName","cTab","cExhibitno",childOrder."cBundletag",
               "cPage","cRefpage","cFilesize", "cFiletype","dIntrestDt","cDescription",flink,web,doc,fact,"cAuthor","cPageRange",
               CASE WHEN childOrder."nBundledetailid" IS NULL THEN bmc."nFileCountDescendant" ELSE NULL END AS "nFileCountDescendant",
               (count(*) OVER())::int AS "nResultTotal"
        FROM childOrder
        LEFT JOIN "BundleMaster" bmc ON bmc."nBundleid" = childOrder."nBundleid"
        ORDER BY serial
        LIMIT ' || perPage || ' OFFSET ' || offsetCount || '
    
	
    ';
 	RAISE notice 'sql_query: %', sql_query;
    -- OPEN ref1 FOR EXECUTE sql_query;
	BEGIN
		OPEN ref1 FOR EXECUTE sql_query;
	
	EXCEPTION WHEN OTHERS THEN
	    RAISE EXCEPTION 'Failed executing search query: %', SQLERRM;
	END;
		
RETURN NEXT ref1;
    
	 
END;
$function$;

COMMIT;
