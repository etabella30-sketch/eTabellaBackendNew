# READ-ONLY folder integrity check on PRODUCTION: eTabella 3.0, Vultr cluster, database etabella_tech_uuid.
# RUN ONLY WITH THE OWNER'S YES for that run: pass -OwnerSaidYes to say you have it. Written 2026-12-16; not run by its author.
#
#   powershell -ExecutionPolicy Bypass -File tools\db-integrity\run-folder-integrity-check-prod.ps1 -OwnerSaidYes [-Out <file>]
#
# - Never the DigitalOcean database: the host must be the Vultr cluster (*.vultrdb.com) and the database etabella_tech_uuid.
# - Read-only three times over: the SQL must open with BEGIN TRANSACTION READ ONLY; end with ROLLBACK; and contain no
#   write statement (else nothing runs); the session runs with default_transaction_read_only=on; the SQL stops unless its
#   transaction is read only. It only SELECTs.
# - No secret is printed: DB_* values come from .env.development into this process's environment only and are removed after.
# - The output names cases and folders: it goes to -Out (default: %TEMP%), not into the repository.
param(
  [switch]$OwnerSaidYes,
  [string]$Out = (Join-Path $env:TEMP ('folder-integrity-prod-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')),
  [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development',
  [string]$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
)
$ErrorActionPreference = 'Stop'
if (-not $OwnerSaidYes) { throw "REFUSED: production needs the owner's yes for this run; pass -OwnerSaidYes once you have it. Nothing was run." }

$sqlFile = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'folder-integrity-check.sql'
$body = (Get-Content -Raw $sqlFile) -replace "`r", '' -split "`n" |
  ForEach-Object { ($_ -replace '--.*$', '') } |
  Where-Object { $_.Trim() -ne '' -and -not $_.TrimStart().StartsWith('\') }
if ($body[0] -notmatch '^\s*BEGIN\s+TRANSACTION\s+READ\s+ONLY\s*;\s*$') { throw 'REFUSED: the SQL does not open with BEGIN TRANSACTION READ ONLY;' }
if ($body[-1] -notmatch '^\s*ROLLBACK\s*;\s*$') { throw 'REFUSED: the SQL does not end with ROLLBACK;' }
if (($body -join "`n") -match '(?i)\b(INSERT|UPDATE|DELETE|MERGE|TRUNCATE|CREATE|ALTER|DROP|GRANT|REVOKE|COPY|VACUUM|REINDEX|CLUSTER|COMMIT|CALL|LOCK|REFRESH|IMPORT|LISTEN|NOTIFY|PREPARE)\b') {
  throw 'REFUSED: the SQL contains a write statement'
}

$vals = @{}
foreach ($line in Get-Content $EnvFile) {
  if ($line -match '^\s*(DB_HOST|DB_PORT|DB_USERNAME|DB_PASSWORD)\s*=\s*(.*)$') {
    $key = $matches[1]
    if ($vals.ContainsKey($key)) { throw "REFUSED: more than one active $key line in $EnvFile" }
    $vals[$key] = $matches[2].Trim().Trim('"').Trim("'")
  }
}
if (-not ($vals['DB_HOST'] -like '*.vultrdb.com')) { throw 'REFUSED: the active DB_HOST is not the Vultr cluster (never the DigitalOcean database)' }

try {
  $env:PGHOST     = $vals['DB_HOST']
  $env:PGPORT     = $vals['DB_PORT']
  $env:PGUSER     = $vals['DB_USERNAME']
  $env:PGPASSWORD = $vals['DB_PASSWORD']
  $env:PGSSLMODE  = 'require'
  $env:PGOPTIONS  = '-c default_transaction_read_only=on'
  $guard = "DO `$g`$ BEGIN IF current_database() <> 'etabella_tech_uuid' THEN RAISE EXCEPTION 'ABORT wrong database'; END IF; IF current_setting('default_transaction_read_only') <> 'on' THEN RAISE EXCEPTION 'ABORT not read-only'; END IF; END `$g`$;"
  & $Psql -X -q -v ON_ERROR_STOP=1 -P pager=off -d etabella_tech_uuid -c $guard -f $sqlFile -o $Out
  if ($LASTEXITCODE -ne 0) { throw "psql stopped with exit code $LASTEXITCODE (see $Out)" }
  Get-Content $Out | Where-Object { $_ -like 'RESULT|*' -or $_ -like 'CHECK|*' }
  Write-Output "Full output (names cases and folders; keep it private): $Out"
}
finally {
  Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
  Remove-Item Env:PGOPTIONS  -ErrorAction SilentlyContinue
  Remove-Item Env:PGHOST, Env:PGPORT, Env:PGUSER, Env:PGSSLMODE -ErrorAction SilentlyContinue
}
