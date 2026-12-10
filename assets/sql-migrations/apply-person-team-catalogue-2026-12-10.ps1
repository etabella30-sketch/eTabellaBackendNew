# Person / team changes of the new permissions: check and apply to etabella_tech_uuid (eTabella 3.0 database)
#   2026-12-10f_person_team_catalogue_changes.up.sql
#
#   1. Check only (changes nothing; read-only session):
#        powershell -ExecutionPolicy Bypass -File .\apply-person-team-catalogue-2026-12-10.ps1
#   2. Apply (check again, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-person-team-catalogue-2026-12-10.ps1 -Apply
#
# What the script does: creates four NEW, empty tables ("UserCatalogueOverride", "UserCatalogueOverrideLog",
# "TeamCatalogueOverride", "TeamCatalogueOverrideLog") and seven NEW functions (et_user_catalogue_role,
# et_team_catalogue_verdict, et_pm_user_catalogue, et_pm_user_catalogue_set, et_pm_team_catalogue,
# et_pm_team_catalogue_set, et_pm_user_catalogue_reset). No existing table, row or function is changed, so there is
# nothing to back up; the kit proves it with a fingerprint of the existing permission tables before and after.
# The kit refuses another database, a database without 2026-12-10e, and any half-done or hand-changed state; a refusal
# changes nothing. A script that fails is rolled back by itself. Run again once applied: writes nothing.
# Verdicts: ready (2026-12-10e there, nothing of this script), applied (this script's seven bodies), refuse (anything else).
#
# The database name is fixed here. Host, port, user and password are read from the back end's env file at run time and
# are never printed.
#
# -TestDatabase <name>: for the LOCAL scratch server only (127.0.0.1:25433, trust login, names starting etabella_scratch_;
# the env file is not read). Never used for production.
param(
    [switch]$Apply,
    [string]$TestDatabase,
    [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development'
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$UpFile = '2026-12-10f_person_team_catalogue_changes.up.sql'
if (-not (Test-Path $Psql)) { throw "psql not found at $Psql" }
if (-not (Test-Path (Join-Path $Here $UpFile))) { throw "Missing $UpFile" }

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
    $tmp = Join-Path $env:TEMP ('ptc-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed. Nothing was changed by this query." }
    return "$($out[0])".Trim()
}

# One word: ready / applied / refuse (the up script's header query, plus 2026-12-10e's et_pm_catalogue body).
$VerdictSql = @'
SELECT CASE WHEN (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.et_pm_catalogue(json, refcursor)')) IS DISTINCT FROM 'bf0f7806a4154296b7641152e6c6926e' THEN 'refuse'
            ELSE (SELECT CASE WHEN count(p.oid) = 0 AND to_regclass('public."UserCatalogueOverride"') IS NULL
                                   AND to_regclass('public."UserCatalogueOverrideLog"') IS NULL AND to_regclass('public."TeamCatalogueOverride"') IS NULL
                                   AND to_regclass('public."TeamCatalogueOverrideLog"') IS NULL THEN 'ready'
                              WHEN count(p.oid) = 7 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) THEN 'applied'
                              ELSE 'refuse' END
                    FROM (VALUES ('public.et_user_catalogue_role(uuid, uuid)',          'c52ff75642950355cf0b2cdd0304b2f0'),
                                 ('public.et_team_catalogue_verdict(uuid, uuid)',       'b093c1662b9af8a2d833df16b2b5c971'),
                                 ('public.et_pm_user_catalogue(json, refcursor)',       'a6c3b250ac9e486cd7cfc7e154b117b3'),
                                 ('public.et_pm_user_catalogue_set(json, refcursor)',   '39fe0b19460864600df668b4e119c418'),
                                 ('public.et_pm_team_catalogue(json, refcursor)',       'b124062d60e1d5e46bf5d74d0c5c6f77'),
                                 ('public.et_pm_team_catalogue_set(json, refcursor)',   '7e335c9f1b02f5b1fee189b77d450f1b'),
                                 ('public.et_pm_user_catalogue_reset(json, refcursor)', 'd6e8f8d0a14a7dd7eafd532d2c430fc8')) f(sig, own)
                    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig)) END;
'@
function Get-Verdict { return (Get-SqlValue $VerdictSql) }
# What must not move: the existing permission tables (count and content).
$FingerprintSql = @'
SELECT string_agg(t || '=' || COALESCE((xpath('/row/c/text()', query_to_xml(format(
         'SELECT count(*) || '':'' || COALESCE(md5(string_agg(x::text, ''|'' ORDER BY x::text)), '''') AS c FROM public.%I x', t), false, true, '')))[1]::text, 'none'), '|' ORDER BY t)
  FROM unnest(ARRAY['PermissionCatalogue', 'UserPermission', 'UserPermissionOverride', 'TeamPermissionOverride',
                    'RolePermission', 'RoleCatalogueGrant', 'CaseRoleCatalogueGrant']) t
 WHERE to_regclass(format('public.%I', t)) IS NOT NULL;
'@
$ReportSql = @'
SELECT t AS new_table, to_regclass(format('public.%I', t)) IS NOT NULL AS present
  FROM unnest(ARRAY['UserCatalogueOverride', 'UserCatalogueOverrideLog', 'TeamCatalogueOverride', 'TeamCatalogueOverrideLog']) t;
SELECT count(*) FILTER (WHERE "nPMid" IS NULL AND "bShowCase") AS new_keys_on_the_case_page FROM public."PermissionCatalogue";
'@

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ReportSql
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
$V = Get-Verdict
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host 'The person / team changes are ALREADY there. Nothing to do.' }
elseif ($V -eq 'ready')   { Write-Host 'READY to apply.' }
else                      { Write-Host 'NOT SAFE TO APPLY (2026-12-10e missing, or a half-done or hand-changed state). Send this output to Claude.' }

if (-not $Apply) { Write-Host "`nCheck only. Nothing was changed."; Clear-Secrets; exit 0 }
if ($V -eq 'applied') { Clear-Secrets; Write-Host 'Nothing applied.'; exit 0 }
if ($V -ne 'ready') { Stop-Kit 'Not applying: the database is not in the expected state. Nothing was changed.' }
$Before = Get-SqlValue $FingerprintSql

# ---- 2. Apply (one transaction; its own guards run first; a refusal changes nothing) ------------------------------------
Set-ReadOnly
$state = Get-Verdict
if ($state -ne 'ready') { Stop-Kit "Not applying: state is '$state'. Nothing was changed. Send this output to Claude." }
Set-Writable
Write-Host "`n== Applying: $UpFile =="
& $Psql @Common -f (Join-Path $Here $UpFile)
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The migration failed and was rolled back by itself. Send the message above to Claude.' }
Set-ReadOnly
if ((Get-Verdict) -ne 'applied') { Stop-Kit 'After-check failed: the functions are not in the expected final state. Send this output to Claude.' }
$After = Get-SqlValue $FingerprintSql
if ($After -ne $Before) { Stop-Kit 'After-check failed: an existing permission table moved. Send this output to Claude.' }

# ---- 3. After (read-only) -----------------------------------------------------------------------------------------------
Write-Host "`n== After =="
Invoke-SqlText $ReportSql
Clear-Secrets
Write-Host 'Applied 2026-12-10f. Every existing permission table unchanged (fingerprint matched).'
Write-Host 'Old coreapi ignores the new functions. The new coreapi routes need its build; the old front end does not call them.'
