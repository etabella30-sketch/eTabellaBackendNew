# Exports and outputs card, decision D2 (a): check and apply to etabella_tech_uuid (eTabella 3.0 database)
#   2026-12-13f_exports_keys_default_on.up.sql
#
#   1. Check only (changes nothing; read-only session): prints check-exports-keys-2026-12-13.sql and the verdict.
#        powershell -ExecutionPolicy Bypass -File .\apply-exports-keys-default-on-2026-12-13.ps1
#   2. Apply (check again, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-exports-keys-default-on-2026-12-13.ps1 -Apply
#
# What the script does: every ACTIVE role gets each of the 15 Exports and outputs keys (all without an old code:
# exp.open_outputs ... exp.delete_all_outputs, see the up script) ON where it
# holds no value for it ("RoleCatalogueGrant" inserts only), and the inserted rows are recorded in the table
# "RoleGrantSeedLog" (made by 2026-12-11c, or here when missing) (batch 2026-12-13f) for the rollback. No stored value, case value, person or team change, other
# key, function or other table changes; the kit proves it with a fingerprint before and after (the new rows and the new
# table left out). The rollback is 2026-12-13f_exports_keys_default_on.down.sql (removes the recorded rows still as
# inserted; it removes data, so it runs only with the owner's yes).
# The kit refuses another database, a catalogue missing one of the 15 keys (or giving one an old code), and a missing table; a refusal changes
# nothing. A script that fails is rolled back by itself. Run again once applied: writes nothing.
# Verdicts: ready (not applied), applied (batch recorded), refuse (anything else).
#
# The database name is fixed here. Host, port, user and password are read from the back end's env file at run time and
# are never printed.
#
# -TestDatabase <name>: for the LOCAL scratch server only (127.0.0.1, -TestPort, default 25433, trust login, names starting etabella_scratch_;
# the env file is not read). Never used for production.
param(
    [switch]$Apply,
    [string]$TestDatabase,
    [int]$TestPort = 25433,
    [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development'
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$UpFile = '2026-12-13f_exports_keys_default_on.up.sql'
$CheckFile = 'check-exports-keys-2026-12-13.sql'
if (-not (Test-Path $Psql)) { throw "psql not found at $Psql" }
if (-not (Test-Path (Join-Path $Here $UpFile))) { throw "Missing $UpFile" }
if (-not (Test-Path (Join-Path $Here $CheckFile))) { throw "Missing $CheckFile" }

if ($TestDatabase) {
    if ($TestDatabase -notmatch '^etabella_scratch_[a-z0-9_]+$') { throw 'TestDatabase must be an etabella_scratch_* database' }
    $Db = $TestDatabase; $DbHost = '127.0.0.1'; $DbPort = "$TestPort"; $DbUser = 'postgres'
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
    $tmp = Join-Path $env:TEMP ('exk13f-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed. Nothing was changed by this query." }
    return "$($out[0])".Trim()
}

# Prerequisites: the up script's own guard list. A query naming "RoleGrantSeedLog" runs only when the table exists.
$PrereqSql = @'
SELECT CASE
  WHEN to_regclass('public."PermissionCatalogue"') IS NULL OR to_regclass('public."RoleCatalogueGrant"') IS NULL
    OR to_regclass('public."RoleMaster"') IS NULL THEN 'refuse'
  WHEN (SELECT count(*) FROM public."PermissionCatalogue" c WHERE c."cKey" IN ('exp.open_outputs', 'exp.prepare_case_package', 'exp.burn_marks_into_package_pdfs', 'exp.export_master_index', 'exp.export_facts_qfacts_and_doclinks', 'exp.export_tags_and_tasks', 'exp.export_transcript_index', 'exp.marked_pdf', 'exp.export_linked_bundle', 'exp.export_timeline', 'exp.download_output', 'exp.regenerate_output', 'exp.share_output_link', 'exp.delete_output', 'exp.delete_all_outputs') AND c."nPMid" IS NULL) <> 15 THEN 'refuse'
  WHEN to_regclass('public."RoleGrantSeedLog"') IS NULL THEN 'ready'
  ELSE 'log'
END;
'@
$LogSql = 'SELECT CASE WHEN count(*) > 0 THEN ''applied'' ELSE ''ready'' END FROM public."RoleGrantSeedLog" WHERE "cBatch" = ''2026-12-13f'';'
function Get-Verdict {
    $p = Get-SqlValue $PrereqSql
    if ($p -eq 'log') { return (Get-SqlValue $LogSql) }
    return $p
}
function Get-Missing {
    return (Get-SqlValue @'
SELECT count(*) FROM public."RoleMaster" r CROSS JOIN public."PermissionCatalogue" c
 WHERE r."cRStatus" = 'A' AND c."cKey" IN ('exp.open_outputs', 'exp.prepare_case_package', 'exp.burn_marks_into_package_pdfs', 'exp.export_master_index', 'exp.export_facts_qfacts_and_doclinks', 'exp.export_tags_and_tasks', 'exp.export_transcript_index', 'exp.marked_pdf', 'exp.export_linked_bundle', 'exp.export_timeline', 'exp.download_output', 'exp.regenerate_output', 'exp.share_output_link', 'exp.delete_output', 'exp.delete_all_outputs') AND c."nPMid" IS NULL
   AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = c."cKey");
'@)
}
# What must not move: every role value stored before (the new rows left out), case values, person and team changes, the
# catalogue, roles, and every function body, column, index and trigger of the public schema (the new table left out).
$FingerprintCore = @'
  UNION ALL
  SELECT 'k ' || to_jsonb(g)::text FROM public."CaseRoleCatalogueGrant" g
  UNION ALL
  SELECT 'p ' || to_jsonb(o)::text FROM public."UserCatalogueOverride" o
  UNION ALL
  SELECT 't ' || to_jsonb(o)::text FROM public."TeamCatalogueOverride" o
  UNION ALL
  SELECT 'r ' || to_jsonb(c)::text FROM public."PermissionCatalogue" c
  UNION ALL
  SELECT 'm ' || to_jsonb(r)::text FROM public."RoleMaster" r
  UNION ALL
  SELECT 'f ' || p.oid::regprocedure::text || ' ' || md5(p.prosrc)
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public'
  UNION ALL
  SELECT 'c ' || table_name || '.' || column_name || ' ' || data_type || ' ' || is_nullable || ' ' || COALESCE(column_default, '')
    FROM information_schema.columns WHERE table_schema = 'public' AND table_name <> 'RoleGrantSeedLog'
  UNION ALL
  SELECT 'i ' || tablename || ' ' || indexdef FROM pg_indexes WHERE schemaname = 'public' AND tablename <> 'RoleGrantSeedLog'
  UNION ALL
  SELECT 'x ' || t.tgrelid::regclass::text || ' ' || t.tgname || ' ' || t.tgenabled::text FROM pg_trigger t
   WHERE NOT t.tgisinternal AND t.tgrelid::regclass::text <> '"RoleGrantSeedLog"'
) s;
'@
$FingerprintBefore = "SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (`n  SELECT 'g ' || to_jsonb(g)::text AS x FROM public.""RoleCatalogueGrant"" g`n" + $FingerprintCore
$FingerprintAfter = @'
SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
  SELECT 'g ' || to_jsonb(g)::text AS x FROM public."RoleCatalogueGrant" g
   WHERE NOT EXISTS (SELECT 1 FROM public."RoleGrantSeedLog" l
                      WHERE l."cBatch" = '2026-12-13f' AND l."nRoleid" = g."nRoleid" AND l."cKey" = g."cKey")
'@ + "`n" + $FingerprintCore

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
& $Psql @Common -A -F ' | ' -f (Join-Path $Here $CheckFile)
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
$V = Get-Verdict
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host '2026-12-13f is ALREADY applied. Nothing to do.' }
elseif ($V -eq 'ready')   { Write-Host "READY to apply: $(Get-Missing) Exports and outputs values would be added, all On." }
else                      { Write-Host 'NOT SAFE TO APPLY (a table is missing, or the catalogue does not hold the 15 keys without an old code). Send this output to Claude.' }

if (-not $Apply) { Write-Host "`nCheck only. Nothing was changed."; Clear-Secrets; exit 0 }
if ($V -eq 'applied') { Clear-Secrets; Write-Host 'Nothing applied.'; exit 0 }
if ($V -ne 'ready') { Stop-Kit 'Not applying: the database is not in the expected state. Nothing was changed.' }
$Before = Get-SqlValue $FingerprintBefore
$Missing = Get-Missing

# ---- 2. Apply (one transaction; its own guards run first; a refusal changes nothing) ------------------------------------
Set-ReadOnly
$state = Get-Verdict
if ($state -ne 'ready') { Stop-Kit "Not applying: state is '$state'. Nothing was changed. Send this output to Claude." }
Set-Writable
Write-Host "`n== Applying: $UpFile =="
& $Psql @Common -f (Join-Path $Here $UpFile)
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The migration failed and was rolled back by itself. Send the message above to Claude.' }
Set-ReadOnly
if ((Get-Verdict) -ne 'applied') { Stop-Kit 'After-check failed: the batch is not recorded. Send this output to Claude.' }
if ((Get-Missing) -ne '0') { Stop-Kit 'After-check failed: an active role still lacks an Exports and outputs value. Send this output to Claude.' }
$Added = Get-SqlValue 'SELECT count(*) FROM public."RoleGrantSeedLog" WHERE "cBatch" = ''2026-12-13f'';'
if ($Added -ne $Missing) { Stop-Kit "After-check failed: $Added values recorded, $Missing expected. Send this output to Claude." }
$After = Get-SqlValue $FingerprintAfter
if ($After -ne $Before) { Stop-Kit 'After-check failed: a stored value, case value, person or team change, catalogue row, role, function, column, index or trigger moved. Send this output to Claude.' }

# ---- 3. After (read-only) -----------------------------------------------------------------------------------------------
Write-Host "`n== After =="
& $Psql @Common -A -F ' | ' -f (Join-Path $Here $CheckFile)
Clear-Secrets
Write-Host "Applied 2026-12-13f: $Added Exports and outputs values added, all On. Everything else unchanged (fingerprint matched)."
Write-Host 'No build needed for this script: the screens and the server read the values on their next check.'
