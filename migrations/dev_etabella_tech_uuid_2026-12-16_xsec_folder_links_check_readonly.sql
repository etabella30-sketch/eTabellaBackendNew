-- READ ONLY check pack for cross-section folder parent links (2026-12-16). SELECT only, inside
-- BEGIN TRANSACTION READ ONLY ... ROLLBACK. Run before and after repairs R-C / R-B (psql, ON_ERROR_STOP).
-- Cross-section folder links: READ-ONLY investigation pack (2026-12-16).
-- Only SELECTs, inside BEGIN TRANSACTION READ ONLY ... ROLLBACK. No temp tables. Writes nothing.
\set ON_ERROR_STOP 1
\pset footer off
-- xl = every folder whose parent sits in another section (child c, parent p)
\set xl 'xl AS (SELECT c."nBundleid" AS cid, c."cBundlename" AS cname, c."nSectionid" AS csec, cs."cFoldertype" AS ctype, cs."nUserid" AS cown, cs."cFolder" AS clabel, cs."nCaseid" AS ccase, p."nBundleid" AS pid, p."cBundlename" AS pname, p."nSectionid" AS psec, ps."cFoldertype" AS ptype, ps."nUserid" AS pown, ps."cFolder" AS plabel, ps."nCaseid" AS pcase, c."dCreateDt" AS cdt, c."nCreateId" AS ccr, c."dUpdateDt" AS cud, p."dCreateDt" AS pdt FROM "BundleMaster" c JOIN "BundleMaster" p ON p."nBundleid" = c."nParentBundleid" JOIN "SectionMaster" cs ON cs."nSectionid" = c."nSectionid" JOIN "SectionMaster" ps ON ps."nSectionid" = p."nSectionid" WHERE c."nSectionid" <> p."nSectionid")'
-- xt = every folder under a link child (the child included), loop-safe (UNION); xs adds its section
\set xs 'xt(root, id) AS (SELECT cid, cid FROM xl UNION SELECT xt.root, b."nBundleid" FROM "BundleMaster" b JOIN xt ON b."nParentBundleid" = xt.id), xs AS (SELECT xt.root, xt.id, b."nSectionid" AS fsec, s."cFoldertype" AS ftype, s."nUserid" AS fown FROM xt JOIN "BundleMaster" b ON b."nBundleid" = xt.id JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid")'
-- xr = folders of the involved cases reachable by browsing: from the section top level down through SAME-section children
\set xr 'xcases AS (SELECT DISTINCT ccase AS cid FROM xl), xr(id) AS (SELECT b."nBundleid" FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nParentBundleid" IS NULL AND s."nCaseid" IN (SELECT cid FROM xcases) UNION SELECT b."nBundleid" FROM "BundleMaster" b JOIN xr ON b."nParentBundleid" = xr.id JOIN "BundleMaster" pb ON pb."nBundleid" = xr.id WHERE b."nSectionid" = pb."nSectionid")'

BEGIN TRANSACTION READ ONLY;
SET LOCAL statement_timeout = '180s';
SET LOCAL jit = off;

\qecho '=== Q0 database + read-only'
SELECT current_database() AS db, current_setting('transaction_read_only') AS tx_read_only, now() AS at;

\qecho '=== Q0b function fingerprints (live bodies, to compare with the repo dump)'
SELECT p.proname, left(md5(pg_get_functiondef(p.oid)), 8) AS md5_8, length(pg_get_functiondef(p.oid)) AS len
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname = 'public' AND p.proname IN ('et_bundles','et_bundle_search','et_bundledetail','et_bundledetail_search',
   'et_assign_bundles','et_unassign_bundles','et_bundlebuilder','et_admin_move_bundles','et_admin_copy_bundles',
   'et_cut_bundles','et_copy_bundles','et_undo_bundles','et_transfer_bundles','et_upload_unzip_extractation',
   'et_upload_checkduplicacy','et_bundle_parentids','et_assign_custombundles','et_share_sectionbundle')
 ORDER BY 1;

\qecho '=== Q0c triggers on BundleMaster / BundleDetail'
SELECT c.relname, t.tgname, t.tgfoid::regproc AS fn, t.tgenabled
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
 WHERE c.relname IN ('BundleMaster','BundleDetail') AND NOT t.tgisinternal ORDER BY 1,2;

\qecho '=== Q1 links by case and pattern (child type <- parent type)'
WITH :xl
SELECT cm."cCasename" AS case_name, left(x.ccase::text, 8) AS case8, x.ctype, x.ptype,
       (x.ccase = x.pcase) AS same_case, (x.cown IS NOT DISTINCT FROM x.pown) AS same_owner,
       count(*) AS links, count(DISTINCT x.csec) AS child_secs, count(DISTINCT x.psec) AS parent_secs,
       min(x.cdt)::date AS first_made, max(x.cdt)::date AS last_made, max(greatest(x.cdt, x.cud))::date AS last_touch
  FROM xl x LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = x.ccase
 GROUP BY 1,2,3,4,5,6 ORDER BY links DESC;

\qecho '=== Q1b links per (child section, parent section): owners, labels, owners still active members'
WITH :xl
SELECT cm."cCasename" AS case_name, x.ctype, left(x.csec::text,8) AS csec8, x.clabel, left(x.cown::text,8) AS cown8,
       x.ptype, left(x.psec::text,8) AS psec8, x.plabel, left(x.pown::text,8) AS pown8, count(*) AS links,
       bool_or(EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = x.ccase AND tr."nUserid" = x.cown AND tr."cStatus" = 'A')) AS cown_active,
       bool_or(EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = x.ccase AND tr."nUserid" = x.pown AND tr."cStatus" = 'A')) AS pown_active,
       min(x.cdt)::date AS first_made, max(x.cdt)::date AS last_made,
       count(DISTINCT x.ccr) AS creators, left(min(x.ccr::text),8) AS a_creator8
  FROM xl x LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = x.ccase
 GROUP BY cm."cCasename", x.ccase, x.ctype, x.csec, x.clabel, x.cown, x.ptype, x.psec, x.plabel, x.pown
 ORDER BY 1, links DESC;

\qecho '=== Q1c when the link children were made: after the 3.0 fork (2026-05-11)? after the cut route was refused (2026-12-08)?'
WITH :xl
SELECT (x.cdt >= '2026-05-11') AS after_v3_fork, (x.cdt >= '2026-12-08') AS after_cut_refused, x.ctype, x.ptype, count(*)
  FROM xl x GROUP BY 1,2,3,4 ORDER BY 1,2,3,4;

\qecho '=== Q1d orphans for context: parent id set but no such folder, by section type'
SELECT s."cFoldertype", (s."nUserid" IS NOT NULL) AS private_section, count(*) AS orphans, count(DISTINCT s."nCaseid") AS cases
  FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
 WHERE b."nParentBundleid" IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "BundleMaster" p WHERE p."nBundleid" = b."nParentBundleid")
 GROUP BY 1,2 ORDER BY 1,2;

\qecho '=== Q2 stray sub-trees per case + pattern: folders, live documents, assignments, shares, hide rows'
WITH RECURSIVE :xl, :xs,
 per AS (SELECT DISTINCT x.ccase, x.ctype, x.ptype, s.id FROM xl x JOIN xs s ON s.root = x.cid)
SELECT cm."cCasename" AS case_name, per.ctype, per.ptype,
       (SELECT count(*) FROM xl x2 WHERE x2.ccase = per.ccase AND x2.ctype = per.ctype AND x2.ptype = per.ptype) AS links,
       count(DISTINCT per.id) AS folders_in_subtrees,
       (SELECT count(*) FROM "BundleDetail" bd WHERE bd."cStatus" = 'C' AND bd."nBundleid" = ANY (array_agg(per.id))) AS live_docs,
       (SELECT coalesce(sum(nullif(bd."cFilesize",'')::numeric),0) FROM "BundleDetail" bd WHERE bd."cStatus" = 'C' AND bd."nBundleid" = ANY (array_agg(per.id)) AND bd."cFilesize" ~ '^[0-9]+$') AS live_bytes,
       (SELECT count(*) FROM "BDAssignment" ba WHERE ba."nBundleid" = ANY (array_agg(per.id))) AS assignments,
       (SELECT count(*) FROM "BDShare" sh WHERE sh."nBundleid" = ANY (array_agg(per.id))) AS share_rows,
       (SELECT count(*) FROM "BMPermission" bp WHERE bp."nBundleid" = ANY (array_agg(per.id))) AS hide_rows
  FROM per LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = per.ccase
 GROUP BY cm."cCasename", per.ccase, per.ctype, per.ptype ORDER BY 1,2,3;

\qecho '=== Q2b live documents in stray sub-trees: document section vs folder section'
WITH RECURSIVE :xl, :xs, f AS (SELECT DISTINCT id, fsec, ftype, fown FROM xs)
SELECT cm."cCasename" AS case_name, f.ftype AS folder_type, ds."cFoldertype" AS doc_section_type,
       (bd."nSectionid" = f.fsec) AS doc_sec_eq_folder_sec, (ds."nUserid" IS NOT DISTINCT FROM f.fown) AS same_owner,
       count(DISTINCT bd."nBundledetailid") AS docs
  FROM f JOIN "BundleDetail" bd ON bd."nBundleid" = f.id AND bd."cStatus" = 'C'
  JOIN "SectionMaster" ds ON ds."nSectionid" = bd."nSectionid"
  LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = ds."nCaseid"
 GROUP BY 1,2,3,4,5 ORDER BY 1,2,3;

\qecho '=== Q2c assignments in stray sub-trees: whose, which section'
WITH RECURSIVE :xl, :xs, f AS (SELECT DISTINCT id, fsec, ftype, fown FROM xs)
SELECT cm."cCasename" AS case_name, f.ftype AS folder_type, (ba."nSectionid" = f.fsec) AS assign_sec_eq_folder_sec,
       (ba."nUserid" IS NOT DISTINCT FROM f.fown) AS by_section_owner, count(*) AS assignments,
       count(DISTINCT ba."nBundledetailid") AS distinct_docs, count(DISTINCT ba."nUserid") AS users
  FROM f JOIN "BDAssignment" ba ON ba."nBundleid" = f.id
  JOIN "SectionMaster" fs ON fs."nSectionid" = f.fsec
  LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = fs."nCaseid"
 GROUP BY 1,2,3,4 ORDER BY 1,2;

\qecho '=== Q3 reachability by browsing, involved cases: unreachable folders per section type'
WITH RECURSIVE :xl, :xs, :xr
SELECT cm."cCasename" AS case_name, s."cFoldertype" AS section_type, (s."nUserid" IS NOT NULL) AS private_section,
       count(*) AS folders, count(*) FILTER (WHERE r.id IS NULL) AS unreachable,
       count(*) FILTER (WHERE r.id IS NULL AND b."nBundleid" IN (SELECT id FROM xs)) AS unreachable_under_cross_link,
       count(*) FILTER (WHERE r.id IS NULL AND b."nParentBundleid" IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "BundleMaster" p WHERE p."nBundleid" = b."nParentBundleid")) AS orphan_parent_missing
  FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
  LEFT JOIN xr r ON r.id = b."nBundleid"
  LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = s."nCaseid"
 WHERE s."nCaseid" IN (SELECT cid FROM xcases)
 GROUP BY 1,2,3 HAVING count(*) FILTER (WHERE r.id IS NULL) > 0 ORDER BY 1,2;

\qecho '=== Q3b documents / assignments in unreachable folders of the involved cases (owner cannot browse to them)'
WITH RECURSIVE :xl, :xr
SELECT cm."cCasename" AS case_name, s."cFoldertype" AS folder_section_type, left(s."nUserid"::text,8) AS owner8,
       count(DISTINCT b."nBundleid") AS unreachable_folders,
       count(DISTINCT bd."nBundledetailid") AS live_docs, count(DISTINCT ba."nBundledetailid") AS assigned_docs,
       count(DISTINCT ba."nUserid") AS assigning_users
  FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
  LEFT JOIN xr r ON r.id = b."nBundleid"
  LEFT JOIN "BundleDetail" bd ON bd."nBundleid" = b."nBundleid" AND bd."cStatus" = 'C'
  LEFT JOIN "BDAssignment" ba ON ba."nBundleid" = b."nBundleid"
  LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = s."nCaseid"
 WHERE s."nCaseid" IN (SELECT cid FROM xcases) AND r.id IS NULL
 GROUP BY 1,2,3 ORDER BY 1,2,3;

\qecho '=== Q4a EXPOSURE folder search (walks UP across sections): link child and parent with different owners'
WITH :xl
SELECT cm."cCasename" AS case_name, x.ctype, left(x.cown::text,8) AS cown8, x.ptype, left(x.pown::text,8) AS pown8,
       count(*) AS links,
       count(*) FILTER (WHERE x.pown IS NOT NULL AND x.cown IS DISTINCT FROM x.pown) AS parent_is_another_persons_private,
       count(*) FILTER (WHERE x.pown IS NULL AND EXISTS (SELECT 1 FROM "BMPermission" bp WHERE bp."nBundleid" = x.pid AND bp."nUserid" = x.cown)) AS parent_shared_but_hidden_from_child_owner,
       count(*) FILTER (WHERE x.cown IS NULL AND x.pown IS NOT NULL) AS shared_child_under_private_parent
  FROM xl x LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = x.ccase
 WHERE x.cown IS DISTINCT FROM x.pown
 GROUP BY 1,2,3,4,5 ORDER BY 1;

\qecho '=== Q4b EXPOSURE counts: shared parent (no owner) with a private stray child'
WITH RECURSIVE :xl, :xs
SELECT cm."cCasename" AS case_name, left(x.pid::text,8) AS parent8, x.pname, to_jsonb(p) ->> 'nFileCount' AS parent_own_count, to_jsonb(p) ->> 'nFileCountDescendant' AS parent_count_shown,
       (SELECT count(*) FROM "BundleDetail" bd WHERE bd."cStatus" = 'C' AND bd."nBundleid" IN (SELECT s.id FROM xs s WHERE s.root = x.cid)) AS live_docs_in_stray,
       (SELECT count(*) FROM "BDAssignment" ba WHERE ba."nBundleid" IN (SELECT s.id FROM xs s WHERE s.root = x.cid)) AS assignments_in_stray,
       NOT EXISTS (SELECT 1 FROM "BundleMaster" k WHERE k."nParentBundleid" = x.pid AND k."nSectionid" = x.psec) AS only_cross_children,
       left(x.cid::text,8) AS child8, x.cname, left(x.cown::text,8) AS cown8, x.cdt AS child_made, left(x.ccr::text,8) AS creator8
  FROM xl x JOIN "BundleMaster" p ON p."nBundleid" = x.pid LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = x.ccase
 WHERE x.pown IS NULL AND x.cown IS NOT NULL ORDER BY 1, x.pname, x.cname;

\qecho '=== Q4c private parent with a SHARED child (Art Lines pattern)'
WITH RECURSIVE :xl, :xs
SELECT cm."cCasename" AS case_name, left(x.cid::text,8) AS child8, x.cname, x.ctype, left(x.pid::text,8) AS parent8, x.pname, x.ptype,
       left(x.pown::text,8) AS pown8, x.plabel, x.cdt AS child_made, left(x.ccr::text,8) AS child_creator8, x.pdt AS parent_made,
       (SELECT count(*) FROM xs s WHERE s.root = x.cid) AS subtree_folders,
       (SELECT count(*) FROM "BundleDetail" bd WHERE bd."cStatus" = 'C' AND bd."nBundleid" IN (SELECT s.id FROM xs s WHERE s.root = x.cid)) AS live_docs,
       (SELECT count(*) FROM "BundleMaster" k WHERE k."nParentBundleid" = x.pid AND k."nSectionid" = x.psec) AS parent_same_section_children,
       (SELECT count(*) FROM "TeamRelation" tr WHERE tr."nCaseid" = x.ccase AND tr."cStatus" = 'A') AS active_members,
       (SELECT count(*) FROM "BMPermission" bp WHERE bp."nBundleid" = x.cid) AS hide_rows_on_child
  FROM xl x LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = x.ccase
 WHERE x.cown IS NULL AND x.pown IS NOT NULL;

\qecho '=== Q4d BDShare rows on a link parent or link child'
WITH :xl
SELECT cm."cCasename" AS case_name, count(*) AS share_rows, count(DISTINCT sh."nUserid") AS share_users
  FROM "BDShare" sh JOIN xl x ON sh."nBundleid" IN (x.pid, x.cid) LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = x.ccase
 GROUP BY 1;

\qecho '=== Q5 cause CB under MB: same-name sibling in the MB parent? CB top folder named like the parent?'
WITH :xl
SELECT cm."cCasename" AS case_name, left(x.cid::text,8) AS child8, x.cname, left(x.pid::text,8) AS parent8, x.pname,
       x.cdt AS child_made, left(x.ccr::text,8) AS creator8, left(x.cown::text,8) AS cown8,
       EXISTS (SELECT 1 FROM "BundleMaster" k WHERE k."nParentBundleid" = x.pid AND k."nSectionid" = x.psec AND upper(btrim(k."cBundlename")) = upper(btrim(x.cname))) AS mb_sibling_same_name,
       EXISTS (SELECT 1 FROM "BundleMaster" k WHERE k."nSectionid" = x.csec AND upper(btrim(k."cBundlename")) = upper(btrim(x.pname))) AS cb_has_folder_named_like_parent,
       (SELECT count(*) FROM "BDAssignment" ba WHERE ba."nBundleid" = x.cid) AS assignments_in_child,
       (SELECT count(*) FROM "BundleDetail" bd WHERE bd."nBundleid" = x.cid AND bd."cStatus" = 'C') AS live_docs_in_child
  FROM xl x LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = x.ccase
 WHERE x.ctype = 'CB' AND x.ptype = 'MB' ORDER BY x.cdt;

\qecho '=== Q5b cause CB under CB: by day, same owner, made by owner, parent made after child'
WITH :xl
SELECT cm."cCasename" AS case_name, x.cdt::date AS child_made_day, (x.cown IS NOT DISTINCT FROM x.pown) AS same_owner,
       (x.ccr IS NOT DISTINCT FROM x.cown) AS made_by_child_owner, (x.cud IS NOT NULL) AS touched_after,
       count(*) AS links, count(DISTINCT x.pid) AS parents, count(DISTINCT x.csec) AS child_secs,
       count(*) FILTER (WHERE x.pdt > x.cdt) AS parent_made_after_child,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM "BundleMaster" k WHERE k."nSectionid" = x.csec AND upper(btrim(k."cBundlename")) = upper(btrim(x.pname)))) AS child_sec_has_folder_named_like_parent,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM "BundleMaster" k WHERE k."nSectionid" = x.psec AND k."nParentBundleid" = x.pid AND k."nBundleid" <> x.cid AND upper(btrim(k."cBundlename")) = upper(btrim(x.cname)))) AS parent_has_same_name_child
  FROM xl x LEFT JOIN "CaseMaster" cm ON cm."nCaseid" = x.ccase
 WHERE x.ctype = 'CB' AND x.ptype = 'CB' GROUP BY 1,2,3,4,5 ORDER BY 1,2;

\qecho '=== Q6 loops: stray folders whose upward walk returns to itself'
WITH RECURSIVE :xl, :xs,
 up(start, id, path, cyc) AS (
  SELECT DISTINCT s.id, s.id, ARRAY[s.id], false FROM xs s
  UNION ALL
  SELECT u.start, b."nParentBundleid", u.path || b."nParentBundleid", b."nParentBundleid" = ANY(u.path)
    FROM up u JOIN "BundleMaster" b ON b."nBundleid" = u.id
   WHERE NOT u.cyc AND b."nParentBundleid" IS NOT NULL AND cardinality(u.path) < 200)
SELECT count(DISTINCT start) AS stray_folders_with_loop_above FROM up WHERE cyc;

\qecho '=== Q7 EXPOSURE private ancestors that folder search hands to another person (names, and what a click lists)'
WITH RECURSIVE :xl,
 anc(cid, ccase, cown, id, sec, own) AS (
   SELECT x.cid, x.ccase, x.cown, x.pid, x.psec, x.pown FROM xl x WHERE x.pown IS NOT NULL AND x.cown IS DISTINCT FROM x.pown
   UNION
   SELECT a.cid, a.ccase, a.cown, b."nParentBundleid", pb."nSectionid", ps."nUserid" FROM anc a JOIN "BundleMaster" b ON b."nBundleid" = a.id
     JOIN "BundleMaster" pb ON pb."nBundleid" = b."nParentBundleid" JOIN "SectionMaster" ps ON ps."nSectionid" = pb."nSectionid"),
 leaked AS (SELECT DISTINCT ccase, id, sec, own FROM anc WHERE own IS NOT NULL)
SELECT cm."cCasename" AS case_name, left(l.own::text,8) AS owner8, count(*) AS private_folders_handed_out,
 (SELECT count(*) FROM "BundleDetail" bd WHERE bd."cStatus"='C' AND bd."nSectionid" = ANY(array_agg(l.sec)) AND bd."nBundleid" = ANY(array_agg(l.id))) AS live_docs_listed_on_click,
 (SELECT count(*) FROM "BundleMaster" k WHERE k."nParentBundleid" = ANY(array_agg(l.id)) AND k."nSectionid" = ANY(array_agg(l.sec))) AS subfolders_listed_on_click
FROM leaked l JOIN "CaseMaster" cm ON cm."nCaseid" = l.ccase GROUP BY cm."cCasename", l.ccase, l.own ORDER BY 1;

\qecho '=== Q8 repair A: event twin of the parent in the child section (same name, creator, creation second)'
WITH :xl, m AS (SELECT x.*, (SELECT count(*) FROM "BundleMaster" t JOIN "BundleMaster" pp ON pp."nBundleid" = x.pid WHERE t."nSectionid" = x.csec AND t."cBundlename" = pp."cBundlename" AND t."nCreateId" IS NOT DISTINCT FROM pp."nCreateId" AND date_trunc('second', t."dCreateDt") = date_trunc('second', pp."dCreateDt")) AS ev_twins FROM xl x WHERE x.cown IS NOT NULL)
SELECT cm."cCasename" AS case_name, m.ctype, m.ptype, m.ev_twins, count(*) AS links FROM m JOIN "CaseMaster" cm ON cm."nCaseid"=m.ccase GROUP BY 1,2,3,4 ORDER BY 1,2,3,4;

\qecho '=== Q9 stray folders: stored counts and depth (trigger columns), to know what a re-parent changes'
WITH :xl
SELECT x.ctype, x.ptype, count(*) AS links,
       sum(coalesce((to_jsonb(c) ->> 'nFileCountDescendant')::int, 0)) AS sum_desc_counts,
       min((to_jsonb(c) ->> 'nHierarchyDepth')::int) AS min_depth, max((to_jsonb(c) ->> 'nHierarchyDepth')::int) AS max_depth
  FROM xl x JOIN "BundleMaster" c ON c."nBundleid" = x.cid GROUP BY 1,2 ORDER BY 1,2;

ROLLBACK;
