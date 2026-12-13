-- check-realtime-keys-2026-12-13.sql
--
-- READ ONLY. Realtime card, owner decision D2 (a) 2026-12-13: what 2026-12-13d_realtime_keys_default_on would
-- change, before anyone runs it. Changes nothing: one READ ONLY transaction, SELECTs only, no temp tables.
-- On production it runs only with the owner's yes. Run:
--   psql -X -A -F ' | ' -f check-realtime-keys-2026-12-13.sql
--
-- Answers
--   1. the state of 2026-12-13d ('ready' / 'applied') and the number of the 6 shown Realtime keys without an old code;
--   2. per ACTIVE role: how many of those keys it holds On, Off, or not at all (the script would add the "not at all"
--      ones as On); its active members in live cases;
--   3. per role: the case values for those keys ("CaseRoleCatalogueGrant": On, Off, following the role);
--   4. people with a choice of their own or a team change for a Realtime key (they keep it whatever the script does);
--   5. active members in live cases whose "TeamRelation" row has no role (no Realtime key whatever the script does);
--   6. the total of values the script would add.
--   Sections 3 and 4 count every rt.* key (the 10 hidden ones included).

BEGIN TRANSACTION READ ONLY;

\echo '1. State'
SELECT CASE WHEN to_regclass('public."RoleGrantSeedLog"') IS NULL THEN 'ready (no log table)'
            ELSE 'log table exists: look at its 2026-12-13d rows' END AS state,
       (SELECT count(*) FROM public."PermissionCatalogue" c WHERE c."cKey" IN ('rt.quick_mark', 'rt.mark_in_realtime', 'rt.compare_with_another_day', 'rt.search_and_word_index', 'rt.open_referenced_documents', 'rt.acknowledge_warnings') AND c."nPMid" IS NULL) AS realtime_keys_shown_without_old_code,
       (SELECT count(*) FROM public."PermissionCatalogue" c WHERE c."cKey" LIKE 'rt.%' AND c."nPMid" IS NOT NULL) AS realtime_keys_with_old_code;

\echo '2. Per active role: Realtime keys On / Off / not stored, and active members in live cases'
SELECT r."cRole" AS role, r."nRoleid" AS role_id,
       count(g."cKey") FILTER (WHERE g."bOn")      AS on_stored,
       count(g."cKey") FILTER (WHERE NOT g."bOn")  AS off_stored,
       (SELECT count(*) FROM public."PermissionCatalogue" c WHERE c."cKey" IN ('rt.quick_mark', 'rt.mark_in_realtime', 'rt.compare_with_another_day', 'rt.search_and_word_index', 'rt.open_referenced_documents', 'rt.acknowledge_warnings') AND c."nPMid" IS NULL)
         - count(g."cKey")                          AS not_stored_would_be_added_on,
       (SELECT count(DISTINCT (tr."nCaseid", tr."nUserid")) FROM public."TeamRelation" tr
          JOIN public."CaseMaster" cm ON cm."nCaseid" = tr."nCaseid" AND NOT COALESCE(cm."isArchived", false)
         WHERE tr."nRoleid" = r."nRoleid" AND tr."cStatus" = 'A') AS active_members_live_cases
  FROM public."RoleMaster" r
  LEFT JOIN public."RoleCatalogueGrant" g
         ON g."nRoleid" = r."nRoleid"
        AND g."cKey" IN (SELECT c."cKey" FROM public."PermissionCatalogue" c WHERE c."cKey" IN ('rt.quick_mark', 'rt.mark_in_realtime', 'rt.compare_with_another_day', 'rt.search_and_word_index', 'rt.open_referenced_documents', 'rt.acknowledge_warnings') AND c."nPMid" IS NULL)
 WHERE r."cRStatus" = 'A'
 GROUP BY r."nRoleid", r."cRole"
 ORDER BY r."cRole", r."nRoleid";

\echo '3. Case values for Realtime keys, per role'
SELECT r."cRole" AS role, k."nRoleid" AS role_id,
       count(*) FILTER (WHERE NOT COALESCE(k."bFollow", false) AND k."bOn")     AS case_on,
       count(*) FILTER (WHERE NOT COALESCE(k."bFollow", false) AND NOT k."bOn") AS case_off,
       count(*) FILTER (WHERE COALESCE(k."bFollow", false))                     AS case_follows_role,
       count(DISTINCT k."nCaseid")                                               AS cases
  FROM public."CaseRoleCatalogueGrant" k
  LEFT JOIN public."RoleMaster" r ON r."nRoleid" = k."nRoleid"
 WHERE k."cKey" LIKE 'rt.%'
 GROUP BY k."nRoleid", r."cRole"
 ORDER BY r."cRole", k."nRoleid";

\echo '4. Person and team changes for Realtime keys'
SELECT 'person' AS kind, count(*) AS rows, count(DISTINCT o."nUserid") AS who
  FROM public."UserCatalogueOverride" o WHERE o."cKey" LIKE 'rt.%'
UNION ALL
SELECT 'team', count(*), count(DISTINCT t."nTeamid")
  FROM public."TeamCatalogueOverride" t WHERE t."cKey" LIKE 'rt.%';

\echo '5. Active members in live cases with no role on their row'
SELECT count(DISTINCT (tr."nCaseid", tr."nUserid")) AS members_without_role,
       count(DISTINCT tr."nCaseid")                 AS cases
  FROM public."TeamRelation" tr
  JOIN public."CaseMaster" cm ON cm."nCaseid" = tr."nCaseid" AND NOT COALESCE(cm."isArchived", false)
 WHERE tr."cStatus" = 'A' AND tr."nRoleid" IS NULL;

\echo '6. Values 2026-12-13d would add (all On)'
SELECT count(*) AS would_add
  FROM public."RoleMaster" r
  CROSS JOIN public."PermissionCatalogue" c
 WHERE r."cRStatus" = 'A' AND c."cKey" IN ('rt.quick_mark', 'rt.mark_in_realtime', 'rt.compare_with_another_day', 'rt.search_and_word_index', 'rt.open_referenced_documents', 'rt.acknowledge_warnings') AND c."nPMid" IS NULL
   AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = c."cKey");

COMMIT;
