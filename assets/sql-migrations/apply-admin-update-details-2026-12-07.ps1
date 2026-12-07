# Admin > Case > Documents, Edit columns and tab references: check and apply the two NEW functions to etabella_tech_uuid
# (eTabella 3.0 database), 2026-12-07. Approved by the owner on 2026-12-07 ("Yes, apply both").
#
#   migrations/dev_etabella_tech_uuid_2026-12-07_admin_update_bundle_tabs.sql    -> public.et_admin_update_bundle_tabs(json, refcursor)
#   migrations/dev_etabella_tech_uuid_2026-12-07_admin_update_bundle_details.sql -> public.et_admin_update_bundle_details(json, refcursor)
#
#   1. Check only (read-only session, changes nothing):
#        powershell -ExecutionPolicy Bypass -File .\apply-admin-update-details-2026-12-07.ps1
#   3. Smoke (after the apply): calls both with a made-up user in a transaction that is rolled back; expects
#      'Case Admin rights required.' from each; writes nothing:
#        powershell -ExecutionPolicy Bypass -File .\apply-admin-update-details-2026-12-07.ps1 -Smoke
#      (run order: 1, 2, 3)
#   2. Apply (checks again, then creates both functions; each script is one transaction):
#        powershell -ExecutionPolicy Bypass -File .\apply-admin-update-details-2026-12-07.ps1 -Apply
#
# Both scripts only CREATE new functions: no table, column, row, index, trigger or grant is touched. -Apply refuses if
# either function already exists (nothing is replaced) or if a table / column the functions use is missing.
# Rollback: DROP FUNCTION public.et_admin_update_bundle_tabs(json, refcursor); DROP FUNCTION public.et_admin_update_bundle_details(json, refcursor);
# Values saved through them stay; their old values are in "BatchlogDetail".
#
# The database name is fixed here. Host, port, user and password are read from ..\..\.env.development at run time and
# are never printed. Every session first checks current_database() = 'etabella_tech_uuid'.
param([switch]$Apply, [switch]$Smoke)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Resolve-Path (Join-Path $Here '..\..')
$Files = @(
    (Join-Path $Root 'migrations\dev_etabella_tech_uuid_2026-12-07_admin_update_bundle_tabs.sql'),
    (Join-Path $Root 'migrations\dev_etabella_tech_uuid_2026-12-07_admin_update_bundle_details.sql')
)
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
if (-not (Test-Path $Psql)) { throw "psql not found at $Psql" }
foreach ($f in $Files) { if (-not (Test-Path $f)) { throw "Missing $f" } }

$Db      = 'etabella_tech_uuid'
$EnvFile = Join-Path $Root '.env.development'
if (-not (Test-Path $EnvFile)) { throw "env file not found at $EnvFile" }
function Get-EnvValue([string]$Name) {
    $line = Get-Content $EnvFile | Where-Object { $_ -match "^\s*$Name\s*=" } | Select-Object -First 1
    if (-not $line) { throw "$Name not found in the env file" }
    return ($line -replace "^\s*$Name\s*=\s*", '').Trim().Trim('"').Trim("'")
}
$DbHost = Get-EnvValue 'DB_HOST'
$DbPort = Get-EnvValue 'DB_PORT'
$DbUser = Get-EnvValue 'DB_USERNAME'
$env:PGPASSWORD = Get-EnvValue 'DB_PASSWORD'
$env:PGSSLMODE  = 'require'

Write-Host "Target: database $Db on $DbHost port $DbPort as $DbUser"
$Common = @('-h', $DbHost, '-p', $DbPort, '-U', $DbUser, '-d', $Db, '-X', '-v', 'ON_ERROR_STOP=1')
function Clear-Secrets { Remove-Item Env:PGPASSWORD, Env:PGOPTIONS -ErrorAction SilentlyContinue }

$GuardSql = "DO `$g`$ BEGIN IF current_database() <> 'etabella_tech_uuid' THEN RAISE EXCEPTION 'ABORT wrong database %', current_database(); END IF; END `$g`$;"

# every table.column the two functions use (taken from the isolated test database)
$Needed = @'
Batchlog.nBlogid Batchlog.nCaseid Batchlog.nSectionid Batchlog.cFilename Batchlog.cBundleids Batchlog.cColumn Batchlog.nCreateId
Batchlog.cStatus Batchlog.dUpdateDt BatchlogDetail.nBLid BatchlogDetail.nBlogid BatchlogDetail.nBundledetailid
BatchlogDetail.column_name BatchlogDetail.old_value BatchlogDetail.new_value BatchlogDetail.isChange
BundleDetail.nBundledetailid BundleDetail.nBundleid BundleDetail.nSectionid BundleDetail.cStatus BundleDetail.cTab
BundleDetail.cFilename BundleDetail.cExhibitno BundleDetail.dIntrestDt BundleDetail.dUpdateDt BundleDetail.nUpdateId
BundleMaster.nBundleid BundleMaster.nSectionid BundleMaster.cBundletag BundleMaster.dUpdateDt BundleMaster.nUpdateId
SectionMaster.nSectionid SectionMaster.nCaseid TeamRelation.nCaseid TeamRelation.nUserid TeamRelation.nRoleid
TeamRelation.cStatus UserMaster.nUserid UserMaster.isAdmin
'@ -split '\s+' | Where-Object { $_ }
$Pairs = ($Needed | ForEach-Object { $t, $c = $_ -split '\.'; "('$t','$c')" }) -join ','

$CheckSql = @"
$GuardSql
SELECT 'database=' || current_database();
SELECT 'existing=' || count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname = 'public' AND p.proname IN ('et_admin_update_bundle_tabs', 'et_admin_update_bundle_details');
SELECT 'missing=' || count(*) || ' ' || coalesce(string_agg(w.t || '.' || w.c, ', '), '')
  FROM (VALUES $Pairs) AS w(t, c)
 WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns ic
                    WHERE ic.table_schema = 'public' AND ic.table_name = w.t AND ic.column_name = w.c);
SELECT 'role8632=' || count(*) FROM "TeamRelation" WHERE "nRoleid"::text LIKE '8632ee5c-%';
SELECT 'nodefault=' || count(*) FROM information_schema.columns
 WHERE table_schema = 'public' AND ((table_name = 'Batchlog' AND column_name = 'nBlogid') OR (table_name = 'BatchlogDetail' AND column_name = 'nBLid'))
   AND column_default IS NULL;
SELECT 'temp=' || has_database_privilege(current_user, current_database(), 'TEMP');
"@

function Invoke-SqlText([string]$Sql, [string[]]$Extra = @()) {
    $tmp = Join-Path $env:TEMP ('aud-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}

try {
    if ($Smoke) {
        $SmokeSql = @"
$GuardSql
BEGIN;
SELECT public.et_admin_update_bundle_tabs('{"nMasterid":"00000000-0000-0000-0000-000000000000","nCaseid":"00000000-0000-0000-0000-000000000000","nSectionid":"00000000-0000-0000-0000-000000000000","jTabs":"[]"}', 'st');
FETCH ALL IN "st";
SELECT public.et_admin_update_bundle_details('{"nMasterid":"00000000-0000-0000-0000-000000000000","nCaseid":"00000000-0000-0000-0000-000000000000","nSectionid":"00000000-0000-0000-0000-000000000000","jFiles":"[]","jFolders":"[]"}', 'sd');
FETCH ALL IN "sd";
ROLLBACK;
"@
        Invoke-SqlText $SmokeSql @('-At') | ForEach-Object { Write-Host "  $_" }
        exit 0
    }
    $env:PGOPTIONS = '-c default_transaction_read_only=on'
    $out = @(Invoke-SqlText $CheckSql @('-At'))
    if ($LASTEXITCODE -ne 0) { throw 'Check failed. Nothing was changed.' }
    $out | ForEach-Object { Write-Host "  $_" }
    $existing = (($out | Where-Object { $_ -like 'existing=*' }) -replace 'existing=', '').Trim()
    $missing  = (($out | Where-Object { $_ -like 'missing=*' }) -replace 'missing=', '').Trim()
    $nodefault = (($out | Where-Object { $_ -like 'nodefault=*' }) -replace 'nodefault=', '').Trim()
    $temp     = (($out | Where-Object { $_ -like 'temp=*' }) -replace 'temp=', '').Trim()
    $ok = ($existing -eq '0') -and ($missing -like '0*') -and ($nodefault -eq '0') -and ($temp -eq 'true')
    if (-not $ok) { Write-Host 'REFUSED: a function already exists, a column or id default is missing, or temp tables are not allowed. Nothing was changed.'; exit 2 }
    Write-Host 'Check OK: both functions are new, every column they use exists, ids have defaults, temp tables allowed.'
    if (-not $Apply) { Write-Host 'Check only. Run again with -Apply to create the two functions.'; exit 0 }

    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
    foreach ($f in $Files) {
        Write-Host "Applying $(Split-Path -Leaf $f)"
        $sql = $GuardSql + "`n" + [System.IO.File]::ReadAllText($f)
        Invoke-SqlText $sql | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Failed on $(Split-Path -Leaf $f). That script's transaction was rolled back." }
    }
    $env:PGOPTIONS = '-c default_transaction_read_only=on'
    $after = @(Invoke-SqlText "$GuardSql`nSELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname IN ('et_admin_update_bundle_tabs', 'et_admin_update_bundle_details') ORDER BY 1;" @('-At')) | Where-Object { $_ -like 'et_admin_*' }
    $after | ForEach-Object { Write-Host "  now present: $_" }
    if ($after.Count -ne 2) { throw 'After the apply, the two functions were not both found.' }
    Write-Host 'Done. No service restart is needed for the functions; coreapi needs the new build for the two calls.'
} finally { Clear-Secrets }
