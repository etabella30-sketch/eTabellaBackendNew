# Role page display rules: check, back up and apply to etabella_tech_uuid (eTabella 3.0 database)
#   2026-12-10e_role_page_display_rules.up.sql
#
#   1. Check only (changes nothing; read-only session):
#        powershell -ExecutionPolicy Bypass -File .\apply-role-page-display-rules-2026-12-10.ps1
#   2. Apply (check again, back up the 186 catalogue rows, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-role-page-display-rules-2026-12-10.ps1 -Apply
#
# What the script does: adds six display columns to "PermissionCatalogue" (cShowHeading, cShowGroup, nShowOrder,
# bShowGlobal, bShowCase, cCaseLabel), fills them for the 186 rows with the owner's final lists of 2026-12-10, and makes
# et_pm_catalogue answer them. No existing column value is changed, no row is added or deleted, no role value is
# written. The kit refuses another database and any catalogue that is not exactly 2026-12-10d's 186 rows; a refusal
# changes nothing. A script that fails is rolled back by itself. Run again once applied: writes nothing.
# Verdicts: ready (186 rows, 2026-12-10d's hash), applied (this script's hash), refuse (anything else).
#
# The database name is fixed here. Host, port, user and password are read from the back end's env file at run
# time and are never printed.
#
# -TestDatabase <name>: for the LOCAL scratch server only (127.0.0.1:25433, trust login, names starting
# etabella_scratch_; the env file is not read). Never used for production.
# -BackupDir <folder>: where the back-up file goes (default: next to this script).
param(
    [switch]$Apply,
    [string]$TestDatabase,
    [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development',
    [string]$BackupDir
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$UpFile = '2026-12-10e_role_page_display_rules.up.sql'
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
    $tmp = Join-Path $env:TEMP ('rpd-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed. Nothing was changed by this query." }
    return "$($out[0])".Trim()
}

# One word: ready / applied / refuse (the up script's own header query, plus et_pm_catalogue's body).
$VerdictSql = @'
SELECT CASE WHEN to_regclass('public."PermissionCatalogue"') IS NULL THEN 'refuse'
            ELSE (SELECT CASE WHEN n = 186 AND h = '548bdc59a601967d9e373c0bc09d0871' AND b = '28823957c0e070bfe3c0194aa9b28e94' THEN 'ready'
                              WHEN n = 186 AND h = 'd3c932383d749688a889584361494dd6' AND b = 'bf0f7806a4154296b7641152e6c6926e' THEN 'applied'
                              ELSE 'refuse' END
                    FROM (SELECT count(*)::int AS n, md5(string_agg(c::text, '|' ORDER BY c."nOrder")) AS h,
                                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                                   WHERE p.oid = to_regprocedure('public.et_pm_catalogue(json, refcursor)')) AS b
                            FROM public."PermissionCatalogue" c) s) END;
'@
function Get-Verdict { return (Get-SqlValue $VerdictSql) }
# What must not move: the seven columns of the 186 rows, and every role value table (count and content).
$FingerprintSql = @'
SELECT (SELECT md5(string_agg(ROW(c."cKey", c."cHeading", c."cGroup", c."cLabel", c."bSensitive", c."nOrder", c."nPMid")::text, '|' ORDER BY c."nOrder"))
          FROM public."PermissionCatalogue" c)
    || '|' || (SELECT count(*) || ':' || COALESCE(md5(string_agg(g::text, '|' ORDER BY g::text)), '') FROM public."RoleCatalogueGrant" g)
    || '|' || COALESCE((xpath('/row/c/text()', query_to_xml('SELECT count(*) || '':'' || COALESCE(md5(string_agg(g::text, ''|'' ORDER BY g::text)), '''') AS c FROM public."CaseRoleCatalogueGrant" g', false, true, '')))[1]::text, 'none');
'@
$ReportSql = @'
SELECT count(*) AS catalogue_rows, md5(string_agg(c::text, '|' ORDER BY c."nOrder")) AS catalogue_hash FROM public."PermissionCatalogue" c;
SELECT column_name, data_type, is_nullable FROM information_schema.columns
 WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue' ORDER BY ordinal_position;
SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS et_pm_catalogue_body FROM pg_proc p
 WHERE p.oid = to_regprocedure('public.et_pm_catalogue(json, refcursor)');
SELECT (SELECT count(*) FROM public."RoleCatalogueGrant") AS global_role_values,
       COALESCE((xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM public."CaseRoleCatalogueGrant"', false, true, '')))[1]::text, 'no table') AS case_role_values;
SELECT c.relname AS tbl, t.tgname AS trigger, CASE t.tgenabled WHEN 'D' THEN 'disabled' ELSE 'enabled' END AS state
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
 WHERE NOT t.tgisinternal AND c.relname = 'PermissionCatalogue' ORDER BY 1, 2;
'@
# After applying: the counts the pages will show.
$AfterSql = @'
SELECT count(*) FILTER (WHERE "bShowGlobal") AS offered_global, count(*) FILTER (WHERE "bShowCase") AS offered_in_a_case,
       count(*) FILTER (WHERE "cCaseLabel" IS NOT NULL) AS case_labels, count(DISTINCT "cShowHeading") AS cards
  FROM public."PermissionCatalogue";
'@

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ReportSql
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
$V = Get-Verdict
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host 'The display rules are ALREADY there. Nothing to do.' }
elseif ($V -eq 'ready')   { Write-Host 'READY to apply.' }
else                      { Write-Host 'NOT SAFE TO APPLY (the catalogue or et_pm_catalogue is not 2026-12-10d''s). Send this output to Claude.' }

if (-not $Apply) { Write-Host "`nCheck only. Nothing was changed."; Clear-Secrets; exit 0 }
if ($V -eq 'applied') { Clear-Secrets; Write-Host 'Nothing applied.'; exit 0 }
if ($V -ne 'ready') { Stop-Kit 'Not applying: the database is not in the expected state. Nothing was changed.' }
$Before = Get-SqlValue $FingerprintSql

# ---- 2. Back-up (still read-only): the 186 catalogue rows as INSERT statements ------------------------------------------
$Stamp  = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$Backup = Join-Path $BackupDir "backup-permission-catalogue-$Stamp.sql"
$BackupSql = @'
SELECT '-- Back-up of "PermissionCatalogue" before 2026-12-10e (role page display rules) on ' || current_database() || ' at ' || now()::text;
SELECT format('INSERT INTO public."PermissionCatalogue" ("cKey", "cHeading", "cGroup", "cLabel", "bSensitive", "nOrder", "nPMid") VALUES (%L, %L, %L, %L, %s, %s, %s) ON CONFLICT DO NOTHING;',
              c."cKey", c."cHeading", c."cGroup", c."cLabel", c."bSensitive", c."nOrder", COALESCE(c."nPMid"::text, 'NULL'))
  FROM public."PermissionCatalogue" c ORDER BY c."nOrder";
'@
Invoke-SqlText $BackupSql @('-At', '-o', $Backup)
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Backup)) { Stop-Kit 'The back-up failed. Nothing was changed.' }
$Saved = @(Select-String -Path $Backup -Pattern '^INSERT INTO public."PermissionCatalogue"').Count
if ($Saved -ne 186) { Stop-Kit "The back-up holds $Saved of 186 catalogue rows. Nothing was changed." }
Write-Host "Back-up of the 186 catalogue rows: $Backup"

# ---- 3. Apply (one transaction; its own guards run first; a refusal changes nothing) ------------------------------------
Set-ReadOnly
$state = Get-Verdict
if ($state -ne 'ready') { Stop-Kit "Not applying: state is '$state'. Nothing was changed. Send this output to Claude." }
Set-Writable
Write-Host "`n== Applying: $UpFile =="
& $Psql @Common -f (Join-Path $Here $UpFile)
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The migration failed and was rolled back by itself. Send the message above to Claude.' }
Set-ReadOnly
if ((Get-Verdict) -ne 'applied') { Stop-Kit 'After-check failed: the catalogue is not in the expected final state. Send this output to Claude.' }
$After = Get-SqlValue $FingerprintSql
if ($After -ne $Before) { Stop-Kit "After-check failed: the seven old columns or role values moved (before $Before, after $After). Send this output to Claude." }

# ---- 4. After (read-only) ---------------------------------------------------------------------------------------------------
Write-Host "`n== After =="
Invoke-SqlText $ReportSql
Invoke-SqlText $AfterSql
Clear-Secrets
Write-Host "Applied 2026-12-10e. The seven old columns and every role value unchanged (fingerprint $After)."
Write-Host 'The front end on the server ignores the new columns (same pages); the new front end reads them. No coreapi build is needed.'
