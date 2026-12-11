# Case card plan C3: check and apply to etabella_tech_uuid (eTabella 3.0 database)
#   2026-12-11b_case_card_global_offer.up.sql
#
#   1. Check only (changes nothing; read-only session):
#        powershell -ExecutionPolicy Bypass -File .\apply-case-card-global-offer-2026-12-11.ps1
#   2. Apply (check again, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-case-card-global-offer-2026-12-11.ps1 -Apply
#
# What the script does: the global role pages stop offering Create case, Archive and unarchive case, Delete case and Set RT
# Simulation document source (super admin rights, not role rights): "PermissionCatalogue"."bShowGlobal" := false for
# exactly those four rows. No other row or column, no role grant and no function changes; the kit proves it with a
# fingerprint of the rest of the catalogue, every role grant, and every function, column, index and trigger of the public
# schema, before and after. The four rows are printed before and after; the rollback is
# 2026-12-11b_case_card_global_offer.down.sql.
# The kit refuses another database, a database without 2026-12-10e, and any half-done or hand-changed state; a refusal
# changes nothing. A script that fails is rolled back by itself. Run again once applied: writes nothing.
# Verdicts: ready (the four offered globally), applied (the four not offered), refuse (anything else).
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
$UpFile = '2026-12-11b_case_card_global_offer.up.sql'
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
    $tmp = Join-Path $env:TEMP ('ccg-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed. Nothing was changed by this query." }
    return "$($out[0])".Trim()
}

# One word: ready / applied / refuse. The prerequisites are the up script's own guard list; the rest is its header query.
$VerdictSql = @'
SELECT CASE
  WHEN to_regclass('public."PermissionCatalogue"') IS NULL
    OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue' AND column_name = 'bShowGlobal')
    OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue' AND column_name = 'bShowCase') THEN 'refuse'
  ELSE (SELECT CASE WHEN count(*) = 4 AND bool_and(c."bShowGlobal")     THEN 'ready'
                    WHEN count(*) = 4 AND bool_and(NOT c."bShowGlobal") THEN 'applied' ELSE 'refuse' END
          FROM public."PermissionCatalogue" c
         WHERE c."cKey" IN ('case.create_case', 'case.archive_and_unarchive_case', 'case.delete_case',
                            'case.set_rt_simulation_document_source')
           AND c."nPMid" IS NULL AND c."bShowCase" = false)
END;
'@
function Get-Verdict { return (Get-SqlValue $VerdictSql) }
# What must not move: the rest of the catalogue (the four "bShowGlobal" values masked), every role grant, and every
# function body, column, index and trigger of the public schema.
$FingerprintSql = @'
SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
  SELECT 'r ' || CASE WHEN c."cKey" IN ('case.create_case', 'case.archive_and_unarchive_case', 'case.delete_case',
                                        'case.set_rt_simulation_document_source')
                      THEN (to_jsonb(c) - 'bShowGlobal')::text ELSE to_jsonb(c)::text END AS x
    FROM public."PermissionCatalogue" c
  UNION ALL
  SELECT 'g ' || to_jsonb(g)::text FROM public."RoleCatalogueGrant" g
  UNION ALL
  SELECT 'k ' || to_jsonb(g)::text FROM public."CaseRoleCatalogueGrant" g
  UNION ALL
  SELECT 'f ' || p.oid::regprocedure::text || ' ' || md5(p.prosrc)
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public'
  UNION ALL
  SELECT 'c ' || table_name || '.' || column_name || ' ' || data_type || ' ' || is_nullable || ' ' || COALESCE(column_default, '')
    FROM information_schema.columns WHERE table_schema = 'public'
  UNION ALL
  SELECT 'i ' || tablename || ' ' || indexdef FROM pg_indexes WHERE schemaname = 'public'
  UNION ALL
  SELECT 't ' || t.tgrelid::regclass::text || ' ' || t.tgname || ' ' || t.tgenabled::text FROM pg_trigger t WHERE NOT t.tgisinternal
) s;
'@
$ReportSql = @'
SELECT c."cKey", c."cLabel", c."bShowGlobal" AS offered_on_global_pages, c."bShowCase" AS offered_in_a_case
  FROM public."PermissionCatalogue" c
 WHERE c."cKey" IN ('case.create_case', 'case.archive_and_unarchive_case', 'case.delete_case',
                    'case.set_rt_simulation_document_source')
 ORDER BY c."nOrder";
'@

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ReportSql
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
$V = Get-Verdict
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host 'The four rows are ALREADY not offered on the global pages. Nothing to do.' }
elseif ($V -eq 'ready')   { Write-Host 'READY to apply.' }
else                      { Write-Host 'NOT SAFE TO APPLY (a prerequisite is missing, or a half-done or hand-changed state). Send this output to Claude.' }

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
if ((Get-Verdict) -ne 'applied') { Stop-Kit 'After-check failed: the four rows are not in the expected final state. Send this output to Claude.' }
$After = Get-SqlValue $FingerprintSql
if ($After -ne $Before) { Stop-Kit 'After-check failed: another catalogue value, role grant, function, column, index or trigger moved. Send this output to Claude.' }

# ---- 3. After (read-only) -----------------------------------------------------------------------------------------------
Write-Host "`n== After =="
Invoke-SqlText $ReportSql
Clear-Secrets
Write-Host 'Applied 2026-12-11b. The rest of the catalogue, every role grant and the schema unchanged (fingerprint matched).'
Write-Host 'No build needed for this script: the role pages read the new values on their next load.'
