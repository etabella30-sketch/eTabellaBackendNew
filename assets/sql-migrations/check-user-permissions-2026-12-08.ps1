# Per-person permissions + team default role: READ-ONLY pre-check of etabella_tech_uuid (eTabella 3.0 database)
# before 2026-12-08_user_permission_override, 2026-12-08b_override_survives_role_writes and 2026-12-08c_team_default_role.
#
#   powershell -ExecutionPolicy Bypass -File .\check-user-permissions-2026-12-08.ps1
#
# Changes nothing: the session is opened with default_transaction_read_only=on and only SELECTs run.
# The database name is fixed here. Host, port, user and password are read from the back end's .env.development at run
# time (as in apply-access-limit-2026-12-05.ps1) and are never printed.
param([string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development')

$ErrorActionPreference = 'Stop'
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
if (-not (Test-Path $Psql))    { throw "psql not found at $Psql" }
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
$env:PGOPTIONS  = '-c default_transaction_read_only=on -c statement_timeout=60000'
Write-Host "Target: database $Db on $DbHost port $DbPort as $DbUser (read-only session)"

$Sql = @'
SELECT current_database() AS db, current_setting('transaction_read_only') AS read_only;
WITH f(mig, sig, prev, own, via) AS (VALUES
 ('A','public.et_pm_user_modules(json, refcursor)','084a31bebe2aa52c5e57a462346494e9','d7ee6dbedd41ffc70d224d367dc2a419',NULL),
 ('A','public.et_admin_case_assignedusers(json, refcursor)','5415b5930b7a3ade04496738937ec893','0fbea51358ffbd0d265647a062581397',NULL),
 ('A','public.et_user_role_denied(uuid, uuid)',NULL,'aae2a7d55a03da3f290fdde5c04c3753',NULL),
 ('A','public.et_user_overrides_apply(uuid, uuid[])',NULL,'20daf3df210d024be06cf8b555fb437a',NULL),
 ('A','public.et_user_overrides_clear(uuid, uuid[], text, uuid)',NULL,'a1dd34381a3bf4afb829082742b175cd',NULL),
 ('A','public.et_user_override_drift(uuid)',NULL,'1bacc83581f25a3e3b1cb12d115f7d56',NULL),
 ('A','public.et_pm_user_override_set(json, refcursor)',NULL,'4d3f8da43492c5f666b70a243a1c7da6',NULL),
 ('B','public.et_pm_update_modules(json, refcursor)','ed9935ac3879be9443d47089d26f9420','4a8be982853c0078b29959da3be8cdc1',NULL),
 ('B','public.et_pm_reset_permission(json, refcursor)','d915bc8b37ba4f210601fabdcd4f36d4','07ee724dcf4bee710cbc6356f0a8e1bd',NULL),
 ('B','public.et_global_role_apply(json, refcursor)','ab39f0afe00acd65587c9421f06936a1','4fe1427ed24ec6a88646fa3e8d6c6afa',NULL),
 ('B','public.et_global_userrole_set(json, refcursor)','020eb9e091dba956fb4d19204ea67e5e','632efb211492c92e0137082d7db3f037',NULL),
 ('B','public.et_user_team_management(json, refcursor)','45ed24f79a28c82b703889591b8f5f60','1e5a78653fbe31eae6f6c3b96b80c077',NULL),
 ('B','public.et_admin_case_teamsetup(json, refcursor)','22b65cda2c742c1b5eab416a546fc060','b6e864b186882f3a808d41a9a4d92b0c',NULL),
 ('C','public.et_teambuilder(json, refcursor)','67bec52536e781e4ae74db7f5761de34','447eadf4b303347c716f84a19fa73865',NULL),
 ('C','public.et_teams(json, refcursor)','1f770e12ff96de58911cf9b9abd6f516','ea48543aece9653edf73566f3d08b69c',NULL),
 ('C','public.et_combo_teams(json, refcursor)','f9fddfc641061c898735c9664c4d771d','15f36b3f855c97bd050b0d597245ab70',NULL),
 ('C','public.et_admin_case_teamsetup(json, refcursor)','b6e864b186882f3a808d41a9a4d92b0c','961562bed59bb493fa69b00169376c4c','22b65cda2c742c1b5eab416a546fc060'),
 ('C','public.et_user_team_management(json, refcursor)','1e5a78653fbe31eae6f6c3b96b80c077','9d1e170da5aace729965b2abd09ffc01','45ed24f79a28c82b703889591b8f5f60'),
 ('C','public.et_team_default_role(uuid, uuid)',NULL,'86137b2523a90e8cfff7c7f85eb71074',NULL))
SELECT f.mig, f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
       CASE WHEN p.oid IS NULL THEN CASE WHEN f.prev IS NULL THEN 'OK missing (new)' ELSE 'STOP missing' END
            WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own  THEN 'already applied'
            WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'OK previous'
            WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.via  THEN 'OK after B'
            ELSE 'STOP differs' END AS state
  FROM f LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig) ORDER BY 1, 2;
SELECT to_regclass('public."UserPermissionOverride"') AS override_table, to_regclass('public."UserPermissionOverrideLog"') AS log_table,
       (SELECT data_type FROM information_schema.columns WHERE table_schema='public' AND table_name='TeamMaster' AND column_name='nDefaultRoleid') AS team_default_col;
SELECT p.oid::regprocedure AS caselist_function, (p.prosrc LIKE '%u."nUserid"%') AS selects_member_id
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = 'et_admindashboard';
SELECT c.relname AS tbl, count(*) AS sym_triggers, count(*) FILTER (WHERE t.tgenabled <> 'D') AS enabled
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
 WHERE NOT t.tgisinternal AND t.tgname ILIKE 'sym_%' AND c.relname IN ('TeamMaster','TeamRelation','UserPermissionOverride') GROUP BY 1;
'@
$tmp = Join-Path $env:TEMP ('upo-' + [guid]::NewGuid().ToString('N') + '.sql')
[System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
try { & $Psql -h $DbHost -p $DbPort -U $DbUser -d $Db -X -v ON_ERROR_STOP=1 -P pager=off -f $tmp; $code = $LASTEXITCODE }
finally { Remove-Item $tmp -ErrorAction SilentlyContinue; Remove-Item Env:PGPASSWORD, Env:PGOPTIONS -ErrorAction SilentlyContinue }
if ($code -ne 0) { throw "The check did not finish (psql exit $code). Nothing was changed." }
Write-Host 'Check finished. Nothing was changed.'
