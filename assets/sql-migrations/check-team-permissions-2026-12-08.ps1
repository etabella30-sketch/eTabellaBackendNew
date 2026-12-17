# Team permission changes: READ-ONLY pre-check of etabella_tech_uuid (eTabella 3.0 database) before
# 2026-12-08d_team_permission_override (Migration D). D needs A, B and C (user permissions + team default role) first.
#
#   powershell -ExecutionPolicy Bypass -File .\check-team-permissions-2026-12-08.ps1
#
# Changes nothing: the session is opened with default_transaction_read_only=on and only SELECTs run.
# The database name is fixed here. Host, port, user and password are read from the back end's .env.development at run
# time (as in check-user-permissions-2026-12-08.ps1) and are never printed.
#
# -TestDatabase <name>: for the LOCAL scratch server only (127.0.0.1:25433, trust login, names starting
# etabella_scratch_). The env file is not read then. Never used for production.
param(
    [string]$TestDatabase,
    [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development'
)

$ErrorActionPreference = 'Stop'
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
if (-not (Test-Path $Psql))    { throw "psql not found at $Psql" }
if ($TestDatabase) {
    if ($TestDatabase -notmatch '^etabella_scratch_[a-z0-9_]+$') { throw 'TestDatabase must be an etabella_scratch_* database' }
    $Db = $TestDatabase; $DbHost = '127.0.0.1'; $DbPort = '25433'; $DbUser = 'postgres'
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    $env:PGSSLMODE = 'disable'
} else {
    if (-not (Test-Path $EnvFile)) { throw "env file not found at $EnvFile" }
    function Get-EnvValue([string]$Name) {
        $line = Get-Content $EnvFile | Where-Object { $_ -match "^\s*$Name\s*=" } | Select-Object -First 1
        if (-not $line) { throw "$Name not found in the env file" }
        return ($line -replace "^\s*$Name\s*=\s*", '').Trim().Trim('"').Trim("'")
    }
    $Db = 'etabella_tech_uuid'
    $DbHost = Get-EnvValue 'DB_HOST'; $DbPort = Get-EnvValue 'DB_PORT'; $DbUser = Get-EnvValue 'DB_USERNAME'
    $env:PGPASSWORD = Get-EnvValue 'DB_PASSWORD'
    $env:PGSSLMODE  = 'require'
}
$env:PGOPTIONS  = '-c default_transaction_read_only=on -c statement_timeout=60000'
Write-Host "Target: database $Db on $DbHost port $DbPort as $DbUser (read-only session)"

# state: 'already applied' = D's own body; 'OK previous' = the A/B/C body D replaces; 'WAITS (before A/B/C)' = a body from
# before A, B or C (or a function A creates that is missing); 'OK missing (new)' = a function D creates; else STOP.
$Sql = @'
SELECT current_database() AS db, current_setting('transaction_read_only') AS read_only, current_user AS connected_as;
WITH f(sig, prev, own, pre, a_creates) AS (VALUES
 ('public.et_user_overrides_apply(uuid, uuid[])','20daf3df210d024be06cf8b555fb437a','1014cfc790777295115b0d56ec2ee7c7',ARRAY[]::text[],true),
 ('public.et_pm_user_modules(json, refcursor)','d7ee6dbedd41ffc70d224d367dc2a419','b899551278bba3e7918ceef9b80d05df',ARRAY['084a31bebe2aa52c5e57a462346494e9'],false),
 ('public.et_user_override_drift(uuid)','1bacc83581f25a3e3b1cb12d115f7d56','713e727093b252d4af9553ea44ce2b04',ARRAY[]::text[],true),
 ('public.et_user_team_management(json, refcursor)','9d1e170da5aace729965b2abd09ffc01','2603a5df3df3bf87d76a07680c869044',ARRAY['45ed24f79a28c82b703889591b8f5f60','1e5a78653fbe31eae6f6c3b96b80c077'],false),
 ('public.et_admin_case_teamsetup(json, refcursor)','961562bed59bb493fa69b00169376c4c','dfa8415343e38db907ca4919cc0e7f08',ARRAY['22b65cda2c742c1b5eab416a546fc060','b6e864b186882f3a808d41a9a4d92b0c'],false),
 ('public.et_teambuilder(json, refcursor)','447eadf4b303347c716f84a19fa73865','49144d1b8763ad3b77555e9ad1e54fd5',ARRAY['67bec52536e781e4ae74db7f5761de34'],false),
 ('public.et_teams(json, refcursor)','ea48543aece9653edf73566f3d08b69c','84f75f88c2ad0a86444af9698773bfed',ARRAY['1f770e12ff96de58911cf9b9abd6f516'],false),
 ('public.et_pm_update_modules(json, refcursor)','4a8be982853c0078b29959da3be8cdc1','e77d529a5e40ee21fd4f201d22983ca1',ARRAY['ed9935ac3879be9443d47089d26f9420'],false),
 ('public.et_pm_reset_permission(json, refcursor)','07ee724dcf4bee710cbc6356f0a8e1bd','bea9107e9cefb26fc01d914f1b82efe4',ARRAY['d915bc8b37ba4f210601fabdcd4f36d4'],false),
 ('public.et_global_userrole_set(json, refcursor)','632efb211492c92e0137082d7db3f037','ac6713af943276adc1fffd17b5387034',ARRAY['020eb9e091dba956fb4d19204ea67e5e'],false),
 ('public.et_team_perm_verdict(uuid, uuid)',NULL,'8fafa47304927c0dc0d61277d2808e0a',ARRAY[]::text[],false),
 ('public.et_perm_recompute(uuid, uuid[], integer[])',NULL,'19500f5abdd2e6512a5e0de8f959c38d',ARRAY[]::text[],false),
 ('public.et_pm_team_override_set(json, refcursor)',NULL,'92fa014da49c5585b207715f807ddce8',ARRAY[]::text[],false),
 ('public.et_pm_team_modules(json, refcursor)',NULL,'c7778fdd79657b846774e79c0c85273e',ARRAY[]::text[],false))
SELECT f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
       CASE WHEN p.oid IS NULL THEN CASE WHEN f.prev IS NULL THEN 'OK missing (new)' WHEN f.a_creates THEN 'WAITS (A not applied)' ELSE 'STOP missing' END
            WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own  THEN 'already applied'
            WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'OK previous'
            WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = ANY (f.pre) THEN 'WAITS (before A/B/C)'
            ELSE 'STOP differs' END AS state
  FROM f LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig) ORDER BY 1;
SELECT to_regclass('public."TeamPermissionOverride"') AS team_override_table, to_regclass('public."TeamPermissionOverrideLog"') AS team_log_table,
       to_regclass('public."UserPermissionOverride"') AS user_override_table_prereq,
       COALESCE((SELECT data_type FROM information_schema.columns WHERE table_schema='public' AND table_name='TeamMaster' AND column_name='nDefaultRoleid'), 'missing') AS "TeamMaster.nDefaultRoleid_prereq";
SELECT t.name AS tbl,
       CASE WHEN to_regclass(t.name) IS NULL THEN 'not there yet'
            ELSE (xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM ' || t.name, false, true, '')))[1]::text END AS rows
  FROM (VALUES ('public."TeamPermissionOverride"'), ('public."TeamPermissionOverrideLog"')) t(name);
SELECT table_name, grantee, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privileges
  FROM information_schema.role_table_grants
 WHERE table_schema = 'public' AND table_name IN ('UserPermissionOverride', 'TeamPermissionOverride', 'TeamPermissionOverrideLog')
 GROUP BY 1, 2 ORDER BY 1, 2;
SELECT 'UserPermissionOverride' AS tbl,
       CASE WHEN to_regclass('public."UserPermissionOverride"') IS NULL THEN NULL
            ELSE has_table_privilege(current_user, 'public."UserPermissionOverride"', 'SELECT') END AS can_select,
       CASE WHEN to_regclass('public."UserPermissionOverride"') IS NULL THEN NULL
            ELSE has_table_privilege(current_user, 'public."UserPermissionOverride"', 'INSERT') END AS can_insert,
       CASE WHEN to_regclass('public."UserPermissionOverride"') IS NULL THEN NULL
            ELSE has_table_privilege(current_user, 'public."UserPermissionOverride"', 'UPDATE') END AS can_update;
SELECT c.relname AS tbl, t.tgname AS trigger, CASE t.tgenabled WHEN 'D' THEN 'disabled' ELSE 'enabled' END AS state
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
 WHERE NOT t.tgisinternal AND t.tgname ILIKE 'sym_%' AND c.relname IN ('TeamMaster', 'TeamRelation') ORDER BY 1, 2;
'@
$tmp = Join-Path $env:TEMP ('tpo-' + [guid]::NewGuid().ToString('N') + '.sql')
[System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
try { & $Psql -h $DbHost -p $DbPort -U $DbUser -d $Db -X -v ON_ERROR_STOP=1 -P pager=off -f $tmp; $code = $LASTEXITCODE }
finally { Remove-Item $tmp -ErrorAction SilentlyContinue; Remove-Item Env:PGPASSWORD, Env:PGOPTIONS -ErrorAction SilentlyContinue }
if ($code -ne 0) { throw "The check did not finish (psql exit $code). Nothing was changed." }
Write-Host 'Check finished. Nothing was changed.'
