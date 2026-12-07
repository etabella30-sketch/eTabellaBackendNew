# Admin > Case > Documents, Move to / Copy to: check and apply the two NEW functions to etabella_tech_uuid
# (eTabella 3.0 database), 2026-12-07. Approved by the owner on 2026-12-07 ("apply that to the production").
#
#   migrations/dev_etabella_tech_uuid_2026-12-07_admin_move_bundles.sql  -> public.et_admin_move_bundles(json, refcursor)
#   migrations/dev_etabella_tech_uuid_2026-12-07_admin_copy_bundles.sql  -> public.et_admin_copy_bundles(json, refcursor)
#
#   1. Check only (read-only session, changes nothing):
#        powershell -ExecutionPolicy Bypass -File .\apply-admin-move-copy-2026-12-07.ps1
#   2. Apply (checks again, then creates both functions; each script is one transaction):
#        powershell -ExecutionPolicy Bypass -File .\apply-admin-move-copy-2026-12-07.ps1 -Apply
#
# Both scripts only CREATE new functions: no table, column, row, index, trigger or grant is touched. -Apply refuses if
# either function already exists (nothing is replaced) or if a table / column the functions use is missing.
# Rollback: DROP FUNCTION public.et_admin_move_bundles(json, refcursor); DROP FUNCTION public.et_admin_copy_bundles(json, refcursor);
#
# The database name is fixed here. Host, port, user and password are read from ..\..\.env.development at run time and
# are never printed. Every session first checks current_database() = 'etabella_tech_uuid'.
param([switch]$Apply)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Resolve-Path (Join-Path $Here '..\..')
$Files = @(
    (Join-Path $Root 'migrations\dev_etabella_tech_uuid_2026-12-07_admin_move_bundles.sql'),
    (Join-Path $Root 'migrations\dev_etabella_tech_uuid_2026-12-07_admin_copy_bundles.sql')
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
BDAttributes.bIsconvert BDAttributes.cDescription BDAttributes.cFVer BDAttributes.cIsPaginate BDAttributes.cPageposition
BDAttributes.jPagination BDAttributes.nBDAid BDAttributes.nBundledetailid BDAttributes.nEStatus BDAttributes.nRotate
BDAttributes.nStartfrom BDPermission.nBundledetailid BDPermission.nTRid BDPermission.nUserid BMPermission.nBundleid
BMPermission.nTRid BMPermission.nUserid BundleDetail.cAuthor BundleDetail.cDesc BundleDetail.cFilename
BundleDetail.cFilesize BundleDetail.cFiletype BundleDetail.cIsindex BundleDetail.cPage BundleDetail.cPath
BundleDetail.cStatus BundleDetail.dCreateDt BundleDetail.dIntrestDt BundleDetail.dUpdateDt BundleDetail.nBundledetailid
BundleDetail.nBundleid BundleDetail.nCreateId BundleDetail.nSectionid BundleDetail.nUpdateId BundleMaster.cBundlename
BundleMaster.cBundletag BundleMaster.dCreateDt BundleMaster.dUpdateDt BundleMaster.nBundleid BundleMaster.nCreateId
BundleMaster.nParentBundleid BundleMaster.nSectionid BundleMaster.nUpdateId CopyFileLog.cNewPath CopyFileLog.cPath
CopyFileLog.dCreateDt CopyFileLog.nBDid CopyFileLog.nBDnewid CopyFileLog.nBatchid CopyFileLog.nBundleid
SectionMaster.dCreateDt SectionMaster.nCaseid SectionMaster.nSectionid SectionMaster.nUserid TeamRelation.cStatus
TeamRelation.nCaseid TeamRelation.nRoleid TeamRelation.nTRid TeamRelation.nUserid UserMaster.cStatus
UserMaster.dCreateDt UserMaster.dUpdateDt UserMaster.isAdmin UserMaster.nCreateId UserMaster.nUpdateId UserMaster.nUserid
'@ -split '\s+' | Where-Object { $_ }
$Pairs = ($Needed | ForEach-Object { $t, $c = $_ -split '\.'; "('$t','$c')" }) -join ','

$CheckSql = @"
$GuardSql
SELECT 'database=' || current_database();
SELECT 'existing=' || count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname = 'public' AND p.proname IN ('et_admin_move_bundles', 'et_admin_copy_bundles');
SELECT 'missing=' || count(*) || ' ' || coalesce(string_agg(w.t || '.' || w.c, ', '), '')
  FROM (VALUES $Pairs) AS w(t, c)
 WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns ic
                    WHERE ic.table_schema = 'public' AND ic.table_name = w.t AND ic.column_name = w.c);
SELECT 'role8632=' || count(*) FROM "TeamRelation" WHERE "nRoleid"::text LIKE '8632ee5c-%';
"@

function Invoke-SqlText([string]$Sql, [string[]]$Extra = @()) {
    $tmp = Join-Path $env:TEMP ('amc-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}

try {
    $env:PGOPTIONS = '-c default_transaction_read_only=on'
    $out = @(Invoke-SqlText $CheckSql @('-At'))
    if ($LASTEXITCODE -ne 0) { throw 'Check failed. Nothing was changed.' }
    $out | ForEach-Object { Write-Host "  $_" }
    $existing = (($out | Where-Object { $_ -like 'existing=*' }) -replace 'existing=', '').Trim()
    $missing  = (($out | Where-Object { $_ -like 'missing=*' }) -replace 'missing=', '').Trim()
    $ok = ($existing -eq '0') -and ($missing -like '0*')
    if (-not $ok) { Write-Host 'REFUSED: a function already exists or a column is missing. Nothing was changed.'; exit 2 }
    Write-Host 'Check OK: both functions are new and every column they use exists.'
    if (-not $Apply) { Write-Host 'Check only. Run again with -Apply to create the two functions.'; exit 0 }

    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
    foreach ($f in $Files) {
        Write-Host "Applying $(Split-Path -Leaf $f)"
        $sql = $GuardSql + "`n" + [System.IO.File]::ReadAllText($f)
        Invoke-SqlText $sql | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Failed on $(Split-Path -Leaf $f). That script's transaction was rolled back." }
    }
    $env:PGOPTIONS = '-c default_transaction_read_only=on'
    $after = @(Invoke-SqlText "$GuardSql`nSELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname IN ('et_admin_move_bundles', 'et_admin_copy_bundles') ORDER BY 1;" @('-At')) | Where-Object { $_ -like 'et_admin_*' }
    $after | ForEach-Object { Write-Host "  now present: $_" }
    if ($after.Count -ne 2) { throw 'After the apply, the two functions were not both found.' }
    Write-Host 'Done. No service restart is needed for the functions; coreapi needs the new build for the two calls.'
} finally { Clear-Secrets }
