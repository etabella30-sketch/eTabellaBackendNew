# Per-person permissions + team default role: check, back up and apply to etabella_tech_uuid (eTabella 3.0 database)
#   A  2026-12-08_user_permission_override.up.sql
#   B  2026-12-08b_override_survives_role_writes.up.sql
#   C  2026-12-08c_team_default_role.up.sql
# in that order. These MUST be on the database BEFORE coreapi built from feat/user-permission-overrides is deployed.
#
#   1. Check only (changes nothing; read-only session):
#        powershell -ExecutionPolicy Bypass -File .\apply-user-permissions-2026-12-08.ps1
#   2. Apply (check again, back up, apply A then B then C, each in its own transaction, check after each):
#        powershell -ExecutionPolicy Bypass -File .\apply-user-permissions-2026-12-08.ps1 -Apply
#      If SymmetricDS had a heartbeat in the last 24 hours, -Apply refuses unless -SymmetricDsChecked is also passed
#      (its triggers on TeamMaster will not carry the new column nDefaultRoleid).
#
# What the three scripts do: no existing row is deleted or changed. They add two tables (UserPermissionOverride,
# UserPermissionOverrideLog), one nullable column with no default (TeamMaster."nDefaultRoleid", no table rewrite), create
# six functions and replace eleven function bodies, each under a hash guard. Each script refuses another database and
# an unexpected function body, and a refusal changes nothing. A script that fails is rolled back by itself; the scripts
# before it stay applied (each is complete on its own), and the kit can be run again: it skips what is already applied.
#
# The database name is fixed here. Host, port, user and password are read from the back end's .env.development at run
# time and are never printed.
#
# -TestDatabase <name>: for the LOCAL scratch server only (127.0.0.1:25433, trust login, names starting
# etabella_scratch_). Never used for production.
param(
    [switch]$Apply,
    [switch]$SymmetricDsChecked,
    [string]$TestDatabase,
    [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development'
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$Steps = @(
    @{ Id = 'A'; File = '2026-12-08_user_permission_override.up.sql' },
    @{ Id = 'B'; File = '2026-12-08b_override_survives_role_writes.up.sql' },
    @{ Id = 'C'; File = '2026-12-08c_team_default_role.up.sql' }
)
if (-not (Test-Path $Psql)) { throw "psql not found at $Psql" }
foreach ($s in $Steps) { if (-not (Test-Path (Join-Path $Here $s.File))) { throw "Missing $($s.File)" } }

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
    $tmp = Join-Path $env:TEMP ('upo-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed. Nothing was changed by this query." }
    return "$($out[0])".Trim()
}

# mig, signature, previous body, this script's own body, body it has before B ran (C only).
$Fn = @'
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
 ('B','public.et_user_team_management(json, refcursor)','45ed24f79a28c82b703889591b8f5f60','1e5a78653fbe31eae6f6c3b96b80c077','9d1e170da5aace729965b2abd09ffc01'),
 ('B','public.et_admin_case_teamsetup(json, refcursor)','22b65cda2c742c1b5eab416a546fc060','b6e864b186882f3a808d41a9a4d92b0c','961562bed59bb493fa69b00169376c4c'),
 ('C','public.et_teambuilder(json, refcursor)','67bec52536e781e4ae74db7f5761de34','447eadf4b303347c716f84a19fa73865',NULL),
 ('C','public.et_teams(json, refcursor)','1f770e12ff96de58911cf9b9abd6f516','ea48543aece9653edf73566f3d08b69c',NULL),
 ('C','public.et_combo_teams(json, refcursor)','f9fddfc641061c898735c9664c4d771d','15f36b3f855c97bd050b0d597245ab70',NULL),
 ('C','public.et_admin_case_teamsetup(json, refcursor)','b6e864b186882f3a808d41a9a4d92b0c','961562bed59bb493fa69b00169376c4c','22b65cda2c742c1b5eab416a546fc060'),
 ('C','public.et_user_team_management(json, refcursor)','1e5a78653fbe31eae6f6c3b96b80c077','9d1e170da5aace729965b2abd09ffc01','45ed24f79a28c82b703889591b8f5f60'),
 ('C','public.et_team_default_role(uuid, uuid)',NULL,'86137b2523a90e8cfff7c7f85eb71074',NULL)),
s AS (SELECT f.mig, f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
             CASE WHEN p.oid IS NULL THEN CASE WHEN f.prev IS NULL THEN 'new' ELSE 'gone' END
                  WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own  THEN 'already'
                  WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'previous'
                  WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.via  THEN 'other'
                  ELSE 'differs' END AS st
        FROM f LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig))
'@
# For B, 'other' = the body C put there later (B is then applied). For C, 'other' = the body before B (C must wait for B).
$ReportSql = $Fn + @'
SELECT mig, sig, live, CASE st WHEN 'new' THEN 'not there yet (new)' WHEN 'gone' THEN 'STOP: missing'
            WHEN 'already' THEN 'already applied' WHEN 'previous' THEN 'previous body: ready'
            WHEN 'other' THEN CASE mig WHEN 'B' THEN 'already applied (then C)' ELSE 'waits for B' END
            ELSE 'STOP: differs' END AS state FROM s ORDER BY 1, 2;
SELECT to_regclass('public."UserPermissionOverride"') AS override_table, to_regclass('public."UserPermissionOverrideLog"') AS log_table,
       COALESCE((SELECT data_type FROM information_schema.columns WHERE table_schema='public' AND table_name='TeamMaster' AND column_name='nDefaultRoleid'), 'missing') AS "TeamMaster.nDefaultRoleid",
       (SELECT count(*) FROM public."TeamMaster") AS teammaster_rows, (SELECT count(*) FROM public."TeamRelation") AS teamrelation_rows;
SELECT c.relname AS tbl, t.tgname AS trigger, CASE t.tgenabled WHEN 'D' THEN 'disabled' ELSE 'enabled' END AS state
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
 WHERE NOT t.tgisinternal AND t.tgname ILIKE 'sym_%' AND c.relname = 'TeamMaster' ORDER BY 1, 2;
'@
$VerdictSql = $Fn + @'
SELECT string_agg(mig || '=' || v, ',' ORDER BY mig) FROM (
  SELECT mig, CASE WHEN bool_and(st = 'already' OR (mig = 'B' AND st = 'other')) THEN 'applied'
                   WHEN bool_and(st IN ('previous', 'new')) THEN 'ready'
                   WHEN mig = 'C' AND bool_and(st IN ('previous', 'new', 'other')) THEN 'waits'
                   ELSE 'refuse' END AS v FROM s GROUP BY mig) x;
'@
function Get-Verdicts {
    $map = @{}
    foreach ($pair in (Get-SqlValue $VerdictSql).Split(',')) { $kv = $pair.Split('='); $map[$kv[0]] = $kv[1] }
    return $map
}

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ReportSql
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
$V = Get-Verdicts
$SymTable  = Get-SqlValue "SELECT COALESCE((SELECT quote_ident(n.nspname) || '.' || quote_ident(c.relname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE c.relkind = 'r' AND c.relname = 'sym_node_host' LIMIT 1), '');"
$SymActive = 'no'
if ($SymTable) {
    $SymActive = Get-SqlValue "SELECT CASE WHEN max(heartbeat_time) > now() - interval '24 hours' THEN 'yes' ELSE 'no' END FROM $SymTable;"
    $SymLast   = Get-SqlValue "SELECT COALESCE(max(heartbeat_time)::text, 'never') FROM $SymTable;"
    Write-Host "SymmetricDS node-host table $SymTable, last heartbeat: $SymLast (active in last 24 h: $SymActive)"
} else { Write-Host 'SymmetricDS: no sym_node_host table' }

$Ok = ($V['A'] -in 'ready', 'applied') -and ($V['B'] -in 'ready', 'applied') -and ($V['C'] -in 'ready', 'waits', 'applied') `
      -and -not ($V['A'] -eq 'ready' -and $V['B'] -eq 'applied') -and -not ($V['B'] -eq 'ready' -and $V['C'] -in 'ready', 'applied')
$Done = ($V['A'] -eq 'applied' -and $V['B'] -eq 'applied' -and $V['C'] -eq 'applied')
Write-Host "`nA: $($V['A']); B: $($V['B']); C: $($V['C'])"
if ($Done)    { Write-Host 'Verdict: all three migrations are ALREADY APPLIED. Nothing to do.' }
elseif ($Ok)  { Write-Host 'Verdict: READY to apply (in order; what is already applied is skipped).' }
else          { Write-Host 'Verdict: NOT SAFE TO APPLY (unexpected state above). Send this output to Claude.' }

if (-not $Apply) { Write-Host "`nCheck only. Nothing was changed."; Clear-Secrets; exit 0 }
if ($Done) { Clear-Secrets; Write-Host 'Nothing applied.'; exit 0 }
if (-not $Ok) { Stop-Kit 'Not applying: the database is not in the expected state. Nothing was changed.' }
if ($SymActive -eq 'yes' -and -not $SymmetricDsChecked) {
    Stop-Kit 'Not applying: SymmetricDS looks active (heartbeat in the last 24 hours). Confirm the nodes, then add -SymmetricDsChecked. Nothing was changed.'
}

# ---- 2. Back-up (still read-only): the live bodies of the eleven functions that are replaced --------------------------------
$Stamp  = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$Backup = Join-Path $Here "backup-user-permissions-$Stamp.sql"
$BackupSql = @'
SELECT '-- Back-up before the 2026-12-08 user-permission migrations on ' || current_database() || ' at ' || now()::text;
SELECT '-- TeamMaster columns: ' || string_agg(column_name || ' ' || data_type, ', ' ORDER BY ordinal_position)
  FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamMaster';
SELECT pg_get_functiondef(p.oid) || ';' FROM unnest(ARRAY[
  'public.et_pm_user_modules(json, refcursor)', 'public.et_admin_case_assignedusers(json, refcursor)',
  'public.et_pm_update_modules(json, refcursor)', 'public.et_pm_reset_permission(json, refcursor)',
  'public.et_global_role_apply(json, refcursor)', 'public.et_global_userrole_set(json, refcursor)',
  'public.et_user_team_management(json, refcursor)', 'public.et_admin_case_teamsetup(json, refcursor)',
  'public.et_teambuilder(json, refcursor)', 'public.et_teams(json, refcursor)', 'public.et_combo_teams(json, refcursor)']) AS n(sig)
  JOIN pg_proc p ON p.oid = to_regprocedure(n.sig);
'@
Invoke-SqlText $BackupSql @('-At', '-o', $Backup)
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Backup)) { Stop-Kit 'The back-up failed. Nothing was changed.' }
$Saved = @(Select-String -Path $Backup -Pattern '^CREATE OR REPLACE FUNCTION').Count
if ($Saved -ne 11) { Stop-Kit "The back-up holds $Saved of 11 functions. Nothing was changed." }
Write-Host "Back-up of the 11 function bodies and the TeamMaster column list: $Backup"

# ---- 3. Apply A, B, C (each file is one transaction; its own guards run first; a refusal changes nothing) -------------------
$Applied = @()
foreach ($s in $Steps) {
    Set-ReadOnly
    $state = (Get-Verdicts)[$s.Id]
    if ($state -eq 'applied') { Write-Host "`n== $($s.Id): already applied, skipped =="; continue }
    if ($state -ne 'ready') { Stop-Kit "Not applying $($s.Id): state is '$state'. Applied in this run: $($Applied -join ', '). Send this output to Claude." }
    Set-Writable
    Write-Host "`n== Applying $($s.Id): $($s.File) =="
    & $Psql @Common -f (Join-Path $Here $s.File)
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Migration $($s.Id) failed and was rolled back by itself. Applied in this run before it: $($Applied -join ', '). Send the message above to Claude." }
    Set-ReadOnly
    if ((Get-Verdicts)[$s.Id] -ne 'applied') { Stop-Kit "After-check of $($s.Id) failed: its functions are not in the expected final state. Send this output to Claude." }
    $Applied += $s.Id
}

# ---- 4. After (read-only) ---------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== After =="
Invoke-SqlText $ReportSql
$After = Get-SqlValue @'
SELECT (to_regclass('public."UserPermissionOverride"') IS NOT NULL AND to_regclass('public."UserPermissionOverrideLog"') IS NOT NULL
        AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='TeamMaster' AND column_name='nDefaultRoleid' AND data_type='uuid'))::text
       || '|' || (SELECT count(*) FROM public."UserPermissionOverride")
       || '|' || (SELECT count(*) FROM public."TeamMaster" WHERE "nDefaultRoleid" IS NOT NULL)
       || '|' || (SELECT count(*) FROM public.et_user_override_drift(NULL));
'@
Clear-Secrets
$p = $After.Split('|')
if ($p[0] -ne 'true') { throw 'After-check failed: tables or column missing. Send this output to Claude.' }
Write-Host "Applied in this run: $($Applied -join ', '). Individual changes stored: $($p[1]) (expected 0); teams with a default role: $($p[2]) (expected 0); drift rows: $($p[3]) (expected 0)."
Write-Host 'Next: deploy coreapi from feat/user-permission-overrides, then the front-end build.'
