# Applies apply_2026-12-07_admin_pagination_files.sql to etabella_tech_uuid (eTabella 3.0 production): the read-only function behind the "not paginated" / "without a tab reference" lists.
# Reads DB_HOST, DB_PORT, DB_USERNAME and DB_PASSWORD from ..\.env.development. The password goes to psql through the
# environment of this window only and is never printed. The database name is always etabella_tech_uuid.
#
#   powershell -ExecutionPolicy Bypass -File "D:\etabella tech\etabella_backend-tech\migrations\apply_2026-12-07_admin_pagination_files.ps1"

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$envFile = Join-Path (Split-Path -Parent $here) '.env.development'
$psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'

function Read-EnvValue([string]$name) {
    $line = Get-Content $envFile | Where-Object { $_ -match "^\s*$name\s*=" } | Select-Object -First 1
    if (-not $line) { throw "$name not found in $envFile" }
    return ($line -replace "^\s*$name\s*=\s*", '').Trim().Trim('"').Trim("'")
}

$dbHost = Read-EnvValue 'DB_HOST'
$dbPort = Read-EnvValue 'DB_PORT'
$dbUser = Read-EnvValue 'DB_USERNAME'
$env:PGPASSWORD = Read-EnvValue 'DB_PASSWORD'
$env:PGSSLMODE = 'require'

Write-Host "Applying to database etabella_tech_uuid on $dbHost`:$dbPort as $dbUser"
try {
    & $psql -h $dbHost -p $dbPort -U $dbUser -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f (Join-Path $here 'apply_2026-12-07_admin_pagination_files.sql')
    if ($LASTEXITCODE -ne 0) { Write-Host "FAILED (exit $LASTEXITCODE): see the message above. If it says ABORT, nothing was changed." -ForegroundColor Red }
    else { Write-Host 'DONE: et_admin_pagination_files created.' -ForegroundColor Green }
} finally {
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
}
