-- =====================================================================================================================
-- 2026-12-17e (upload17e). ZIP unpacking: files at the ZIP root, same-named files, unique storage paths.
-- Owner: "Fix ZIP bugs" + decision "Follow the setting" (2026-12-17). Applied on the isolated test copy first; production
-- (etabella_tech_uuid) only after the owner's separate yes. Replaces ONE procedure, changes no table and no row.
-- Rollback: dev_etabella_tech_uuid_2026-12-17e_unzip_duplicates_rollback.sql (the body before, md5(prosrc) 11301335).
-- Test:     dev_etabella_tech_uuid_2026-12-17e_unzip_duplicates_test.sql (8 checks, one transaction, ROLLBACK).
--
-- What was wrong in et_upload_unzip_extractation (production and test copy, md5(prosrc) 11301335):
--   1. A file at the ZIP root uploaded to a section root (nBundleid NULL): the "already there?" check and the final
--      lookup compared "nBundleid" = NULL, which is never true. The document row was inserted but never returned, so the
--      unpacking failed in its database step and left an unlinked 'P' row (10 such rows on production, 2025-09-25).
--   2. A file whose name matched a document already in the same folder was NOT inserted; the lookup returned the
--      EXISTING document and its storage path, so the unpacked bytes were written over that document's file: no
--      earlier version, no question asked, whatever the upload's "If a file already exists" setting.
--   3. Storage names were 'dc_' + a random number below 10^9; a ZIP of 200,000 files gets about 20 pairs with the same
--      name, and the second file of a pair overwrites the first in storage.
-- Now:
--   - every new document gets its id first, and its storage path from that id: 'doc/case<case>/dc_<id hex>.<ext>'
--     (always unique; fits the upload service's path rule [A-Za-z0-9_-]{1,128});
--   - the result is matched by that id, never by name, so section-root files are returned like any other;
--   - parameter "cDuplicates": 'skip' leaves a file out when a document with exactly that name is already in that
--     folder (the same rule the page's check uses for single files); anything else (absent = old page) = 'keep':
--     the file becomes a new document beside the existing one. Nothing is ever written over an existing document;
--   - the cursor gains one column, "cDuplicate": 'skipped' (no document, no path), 'kept' (new document beside a
--     same-named one) or NULL. Columns before it are unchanged, same names, same order.
-- Folders are handled exactly as before (an existing folder of the same name is reused).
-- =====================================================================================================================
CREATE OR REPLACE FUNCTION public.et_upload_unzip_extractation(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
declare nUserid uuid;nBundleid uuid;nSectionid uuid;jFolders jsonb;nCaseid uuid;nExistsid uuid;parentid uuid;
rec jsonb;nMainbundleid uuid;nJobid uuid;cDup text;
BEGIN
-- upload17e: ZIP root files, same-named files (cDuplicates keep|skip), unique storage paths.

nUserid := NULLIF(parameter ->>'nUserid','')::uuid;
nBundleid := NULLIF(parameter ->>'nBundleid','')::uuid;
nSectionid := NULLIF(parameter ->>'nSectionid','')::uuid;
jFolders := parameter ->>'jFolders';
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
nMainbundleid := NULLIF(parameter ->>'nBundleid','')::uuid;
nJobid := NULLIF(parameter ->>'nJobid','')::uuid;
cDup := CASE WHEN lower(trim(coalesce(parameter ->>'cDuplicates',''))) = 'skip' THEN 'skip' ELSE 'keep' END;

drop table if exists temp_folders;
create temp table temp_folders as
select * from jsonb_to_recordset(jFolders) as ("id" text,"name" text,"parentId" text,"nBundleid" uuid,"isFolder" boolean,"nParentbundleid" uuid,"nBundledetailid" uuid,"cSavepath" text,"path" text,"cDuplicate" text);

    FOR rec IN SELECT * FROM jsonb_array_elements(jFolders)
     LOOP

     if(rec->>'isFolder')then
        nExistsid = null::uuid;
        parentid = nBundleid;

        if(coalesce(rec->>'parentId','0')!='0')then
            if exists (select * from "BundleMaster" where "nSectionid" = nSectionid and "cTempid" = rec->>'parentId' )then
            nBundleid := (select "nBundleid" from "BundleMaster" where "nSectionid" = nSectionid and "cTempid" = rec->>'parentId' limit 1);
            end if;
        else
            nBundleid := nMainbundleid;
        end if;
        nExistsid = (select "nBundleid" from "BundleMaster" where "nSectionid" = nSectionid and "nParentBundleid" IS not distinct from nBundleid and trim(upper("cBundlename")) = trim(upper(rec->>'name')) order by "nBundleid" desc limit 1);
            if (nExistsid IS NULL)then
                parentid := coalesce((select "nBundleid" from "BundleMaster" where "cTempid" = rec->>'parentId' and "nSectionid" = nSectionid order by "nBundleid" desc limit 1), nMainbundleid);
                insert into "BundleMaster"("cBundlename","nParentBundleid","cTempid","nSectionid","nCreateId","dCreateDt")
                values(rec->>'name',parentid,rec->>'id',nSectionid,nUserid,now())
				returning "nBundleid" into nExistsid;

                update temp_folders set "nBundleid" = nExistsid where "id" = rec->>'id';
                update temp_folders set "nParentbundleid" = nExistsid where "parentId" = rec->>'id';
            else
                update "BundleMaster" set "cTempid" = rec->>'id' where "nBundleid" = nExistsid;
                update temp_folders set "nBundleid" = nExistsid where "id" = rec->>'id';
                update temp_folders set "nParentbundleid" = nExistsid where "parentId" = rec->>'id';

            end if;

        end if;

    END LOOP;

-- The folder each file goes to: the upload's folder (NULL = section root) for a file at the ZIP root.
update temp_folders t set "nParentbundleid" = nMainbundleid where trim(coalesce(t."parentId",'0')) = '0';

update "UploadDetail" u set "nFiles" = (select count(*) from temp_folders t where "isFolder" = false)
from "JobMaster" j where j."nJobid" = nJobid and j."nUDid" = u."nUDid";

-- Same name already in that folder (exact name, as the page's check for single files): skipped, or kept beside.
update temp_folders t set "cDuplicate" = case when cDup = 'skip' then 'skipped' else 'kept' end
where t."isFolder" = false
  and exists (select 1 from "BundleDetail" bd
               where bd."nSectionid" = nSectionid
                 and bd."nBundleid" is not distinct from t."nParentbundleid"
                 and bd."cFilename" = t."name");

-- Every file that is saved gets its own new document id, and a storage path made from that id.
update temp_folders t set "nBundledetailid" = gen_random_uuid()
where t."isFolder" = false and t."cDuplicate" is distinct from 'skipped';
update temp_folders t set "cSavepath" = 'doc/case' || nCaseid || '/dc_' || replace(t."nBundledetailid"::text,'-','') || '.' || split_part(t."name",'.',-1)
where t."nBundledetailid" is not null;

with inserted as (
insert into "BundleDetail"("nBundledetailid","nBundleid","cFilename","cPath","dCreateDt","nCreateId","nSectionid","cStatus")
select t."nBundledetailid", t."nParentbundleid", t."name", t."cSavepath", now(), nUserid, nSectionid, 'P'
from temp_folders t
where t."isFolder" = false and t."nBundledetailid" is not null
RETURNING "nBundledetailid"
)
insert into "BDAttributes"("nBundledetailid")
SELECT "nBundledetailid" FROM inserted;

open ref for
    select nMainbundleid,"id","name","nBundledetailid","cSavepath","path","parentId","nParentbundleid","cDuplicate"
    from temp_folders
    where "isFolder" = false;

 RETURN ref;
    END;
$function$;
