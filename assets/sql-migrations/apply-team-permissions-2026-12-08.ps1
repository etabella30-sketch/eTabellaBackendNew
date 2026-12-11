# Team permission changes: check, back up and apply to etabella_tech_uuid (eTabella 3.0 database)
#   D  2026-12-08d_team_permission_override.up.sql
# D needs A, B and C (apply-user-permissions-2026-12-08.ps1) on the database first. D MUST be on the database BEFORE
# coreapi built with the team-permission endpoints is deployed.
#
#   1. Check only (changes nothing; read-only session):
#        powershell -ExecutionPolicy Bypass -File .\apply-team-permissions-2026-12-08.ps1
#   2. Apply (check again, back up the ten bodies D replaces, apply D in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-team-permissions-2026-12-08.ps1 -Apply
#      If SymmetricDS had a heartbeat in the last 24 hours, -Apply refuses unless -SymmetricDsChecked is also passed
#      (D adds two tables that SymmetricDS has no triggers for).
#
# What the script does: no existing row is deleted or changed. It adds two empty tables (TeamPermissionOverride,
# TeamPermissionOverrideLog), creates four functions and replaces ten function bodies, each under a hash guard. The
# script refuses another database and an unexpected function body, and a refusal changes nothing. A script that fails is
# rolled back by itself. The kit can be run again: once D is applied it writes nothing.
# Verdicts: ready (the ten functions have their A/B/C body, the new ones and both tables are missing), applied (all at D's
# own body, both tables there), waits (A, B or C not applied yet), refuse (anything else, or mixed).
#
# The database name is fixed here. Host, port, user and password are read from the back end's .env.development at run
# time and are never printed.
#
# -TestDatabase <name>: for the LOCAL scratch server only (127.0.0.1:25433, trust login, names starting
# etabella_scratch_; the env file is not read). Never used for production.
# -BackupDir <folder>: where the back-up file goes (default: next to this script).
param(
    [switch]$Apply,
    [switch]$SymmetricDsChecked,
    [string]$TestDatabase,
    [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development',
    [string]$BackupDir
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$UpFile = '2026-12-08d_team_permission_override.up.sql'
if (-not (Test-Path $Psql)) { throw "psql not found at $Psql" }
if (-not (Test-Path (Join-Path $Here $UpFile))) { throw "Missing $UpFile" }
if (-not $BackupDir) { $BackupDir = $Here }

if ($TestDatabase) {
    if ($TestDatabase -notmatch '^etabella_scratch_[a-z0-9_]+$') { throw 'TestDatabase must be an etabella_scratch_* database' }
    $Db = $TestDatabase; $DbHost = '127.0.0.1'; $DbPort = '25433'; $DbUser = 'postgres'
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    $env:PGSSLMODE = 'disable'
    $Guard = "-c etabella.expected_database=$TestDatabase"
} else {
    $Db = 'etabella_tech_uuid'
    if (-not (Test-Path $EnvFile)) { throw "env file not found at $EnvFile" }
    function Get-EnvValue([string]$Name) {
        $line = Get-Content $EnvFile | Where-Object { $_ -match "^\s*$Name\s*=" } | Select-Object -First 1
        if (-not $line) { throw "$Name not found in the env file" }
        return ($line -replace "^\s*$Name\s*=\s*", '').Trim().Trim('"').Trim("'")
    }
    $DbHost = Get-EnvValue 'DB_HOST'; $DbPort = Get-EnvValue 'DB_PORT'; $DbUser = Get-EnvValue 'DB_USERNAME'
    $env:PGPASSWORD = Get-EnvValue 'DB_PASSWORD'
    $env:PGSSLMODE  = 'require'
    $Guard = ''
}
Write-Host "Target: database $Db on $DbHost port $DbPort as $DbUser"
$Common = @('-h', $DbHost, '-p', $DbPort, '-U', $DbUser, '-d', $Db, '-X', '-v', 'ON_ERROR_STOP=1', '-P', 'pager=off')

function Set-ReadOnly { $env:PGOPTIONS = ("-c default_transaction_read_only=on $Guard").Trim() }
function Set-Writable { if ($Guard) { $env:PGOPTIONS = $Guard } else { Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue } }
function Clear-Secrets { Remove-Item Env:PGPASSWORD, Env:PGOPTIONS -ErrorAction SilentlyContinue }
function Stop-Kit([string]$Message) { Clear-Secrets; throw $Message }
function Invoke-SqlText([string]$Sql, [string[]]$Extra = @()) {
    $tmp = Join-Path $env:TEMP ('tpo-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed. Nothing was changed by this query." }
    return "$($out[0])".Trim()
}

# sig, previous body (A/B/C), this script's own body, bodies from before A/B/C, whether A creates the function.
$Fn = @'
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
 ('public.et_pm_team_modules(json, refcursor)',NULL,'c7778fdd79657b846774e79c0c85273e',ARRAY[]::text[],false)),
s AS (SELECT f.sig, (f.prev IS NULL) AS is_new, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
             CASE WHEN p.oid IS NULL THEN CASE WHEN f.prev IS NULL THEN 'new' WHEN f.a_creates THEN 'early' ELSE 'gone' END
                  WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own  THEN 'already'
                  WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'previous'
                  WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = ANY (f.pre) THEN 'early'
                  ELSE 'differs' END AS st
        FROM f LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig))
'@
$ReportSql = $Fn + @'
SELECT sig, live, CASE st WHEN 'new' THEN 'not there yet (new)' WHEN 'gone' THEN 'STOP: missing'
            WHEN 'already' THEN 'already applied' WHEN 'previous' THEN 'previous body: ready'
            WHEN 'early' THEN 'waits for A/B/C' ELSE 'STOP: differs' END AS state FROM s ORDER BY 1;
SELECT to_regclass('public."TeamPermissionOverride"') AS team_override_table, to_regclass('public."TeamPermissionOverrideLog"') AS team_log_table,
       to_regclass('public."UserPermissionOverride"') AS user_override_table_prereq,
       COALESCE((SELECT data_type FROM information_schema.columns WHERE table_schema='public' AND table_name='TeamMaster' AND column_name='nDefaultRoleid'), 'missing') AS "TeamMaster.nDefaultRoleid_prereq",
       (SELECT count(*) FROM public."TeamMaster") AS teammaster_rows, (SELECT count(*) FROM public."TeamRelation") AS teamrelation_rows;
SELECT t.name AS tbl,
       CASE WHEN to_regclass(t.name) IS NULL THEN 'not there yet'
            ELSE (xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM ' || t.name, false, true, '')))[1]::text END AS rows
  FROM (VALUES ('public."TeamPermissionOverride"'), ('public."TeamPermissionOverrideLog"')) t(name);
SELECT table_name, grantee, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privileges
  FROM information_schema.role_table_grants
 WHERE table_schema = 'public' AND table_name IN ('UserPermissionOverride', 'TeamPermissionOverride', 'TeamPermissionOverrideLog')
 GROUP BY 1, 2 ORDER BY 1, 2;
SELECT c.relname AS tbl, t.tgname AS trigger, CASE t.tgenabled WHEN 'D' THEN 'disabled' ELSE 'enabled' END AS state
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
 WHERE NOT t.tgisinternal AND t.tgname ILIKE 'sym_%' AND c.relname IN ('TeamMaster', 'TeamRelation') ORDER BY 1, 2;
'@
# One word: applied / ready / waits / refuse.
$VerdictSql = $Fn + @'
, t AS (SELECT (to_regclass('public."TeamPermissionOverride"') IS NOT NULL)::int + (to_regclass('public."TeamPermissionOverrideLog"') IS NOT NULL)::int AS n_tables,
               (to_regclass('public."UserPermissionOverride"') IS NOT NULL AND EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema='public' AND table_name='TeamMaster' AND column_name='nDefaultRoleid')) AS prereq)
SELECT CASE
  WHEN (SELECT bool_and(st = 'already') FROM s) AND (SELECT n_tables FROM t) = 2 THEN 'applied'
  WHEN (SELECT bool_and(st = 'previous' OR (is_new AND st = 'new')) FROM s) AND (SELECT n_tables FROM t) = 0 AND (SELECT prereq FROM t) THEN 'ready'
  WHEN (SELECT bool_and(st IN ('previous', 'early') OR (is_new AND st = 'new')) FROM s) AND (SELECT n_tables FROM t) = 0
       AND ((SELECT bool_or(st = 'early') FROM s) OR NOT (SELECT prereq FROM t)) THEN 'waits'
  ELSE 'refuse' END;
'@
function Get-Verdict { return (Get-SqlValue $VerdictSql) }

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ReportSql
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
$V = Get-Verdict
$SymTable  = Get-SqlValue "SELECT COALESCE((SELECT quote_ident(n.nspname) || '.' || quote_ident(c.relname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE c.relkind = 'r' AND c.relname = 'sym_node_host' LIMIT 1), '');"
$SymActive = 'no'
if ($SymTable) {
    $SymActive = Get-SqlValue "SELECT CASE WHEN max(heartbeat_time) > now() - interval '24 hours' THEN 'yes' ELSE 'no' END FROM $SymTable;"
    $SymLast   = Get-SqlValue "SELECT COALESCE(max(heartbeat_time)::text, 'never') FROM $SymTable;"
    Write-Host "SymmetricDS node-host table $SymTable, last heartbeat: $SymLast (active in last 24 h: $SymActive)"
} else { Write-Host 'SymmetricDS: no sym_node_host table' }

Write-Host "`nD: $V"
if     ($V -eq 'applied') { Write-Host 'Verdict: migration D is ALREADY APPLIED. Nothing to do.' }
elseif ($V -eq 'ready')   { Write-Host 'Verdict: READY to apply.' }
elseif ($V -eq 'waits')   { Write-Host 'Verdict: WAITS. A, B and C (apply-user-permissions-2026-12-08.ps1) must be applied first. Nothing to do yet.' }
else                      { Write-Host 'Verdict: NOT SAFE TO APPLY (unexpected state above). Send this output to Claude.' }

if (-not $Apply) { Write-Host "`nCheck only. Nothing was changed."; Clear-Secrets; exit 0 }
if ($V -eq 'applied') { Clear-Secrets; Write-Host 'Nothing applied.'; exit 0 }
if ($V -ne 'ready') { Stop-Kit 'Not applying: the database is not in the expected state. Nothing was changed.' }
if ($SymActive -eq 'yes' -and -not $SymmetricDsChecked) {
    Stop-Kit 'Not applying: SymmetricDS looks active (heartbeat in the last 24 hours). Confirm the nodes, then add -SymmetricDsChecked. Nothing was changed.'
}

# ---- 2. Back-up (still read-only): the live bodies of the ten functions that are replaced -------------------------------------
$Stamp  = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$Backup = Join-Path $BackupDir "backup-team-permissions-$Stamp.sql"
$BackupSql = @'
SELECT '-- Back-up before the 2026-12-08d team-permission migration on ' || current_database() || ' at ' || now()::text;
SELECT pg_get_functiondef(p.oid) || ';' FROM unnest(ARRAY[
  'public.et_user_overrides_apply(uuid, uuid[])', 'public.et_pm_user_modules(json, refcursor)',
  'public.et_user_override_drift(uuid)', 'public.et_user_team_management(json, refcursor)',
  'public.et_admin_case_teamsetup(json, refcursor)', 'public.et_teambuilder(json, refcursor)',
  'public.et_teams(json, refcursor)', 'public.et_pm_update_modules(json, refcursor)',
  'public.et_pm_reset_permission(json, refcursor)', 'public.et_global_userrole_set(json, refcursor)']) AS n(sig)
  JOIN pg_proc p ON p.oid = to_regprocedure(n.sig);
'@
Invoke-SqlText $BackupSql @('-At', '-o', $Backup)
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Backup)) { Stop-Kit 'The back-up failed. Nothing was changed.' }
$Saved = @(Select-String -Path $Backup -Pattern '^CREATE OR REPLACE FUNCTION').Count
if ($Saved -ne 10) { Stop-Kit "The back-up holds $Saved of 10 functions. Nothing was changed." }
Write-Host "Back-up of the 10 function bodies: $Backup"

# ---- 3. Apply D (one transaction; its own guards run first; a refusal changes nothing) ----------------------------------------
Set-ReadOnly
$state = Get-Verdict
if ($state -ne 'ready') { Stop-Kit "Not applying: state is '$state'. Nothing was changed. Send this output to Claude." }
Set-Writable
Write-Host "`n== Applying: $UpFile =="
& $Psql @Common -f (Join-Path $Here $UpFile)
if ($LASTEXITCODE -ne 0) { Stop-Kit 'Migration D failed and was rolled back by itself. Send the message above to Claude.' }
Set-ReadOnly
if ((Get-Verdict) -ne 'applied') { Stop-Kit 'After-check of D failed: its functions or tables are not in the expected final state. Send this output to Claude.' }

# ---- 4. After (read-only) ---------------------------------------------------------------------------------------------------
Write-Host "`n== After =="
Invoke-SqlText $ReportSql
$After = Get-SqlValue @'
SELECT (SELECT count(*) FROM public."TeamPermissionOverride") || '|' || (SELECT count(*) FROM public."TeamPermissionOverrideLog")
       || '|' || (SELECT count(*) FROM public.et_user_override_drift(NULL));
'@
Clear-Secrets
$p = $After.Split('|')
Write-Host "Applied D. Team changes stored: $($p[0]) (expected 0); log rows: $($p[1]) (expected 0); drift rows: $($p[2]) (expected 0)."
Write-Host 'Next: deploy coreapi with the team-permission endpoints, then the front-end build.'
