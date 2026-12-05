<#
Admin Cases list: caller rule (owner approved the SQL on 2026-12-04).

Runs in the owner's own terminal. It asks for the database password itself (kept in this process only, never printed,
never written to disk) and reads no .env file.

  Step 1, read only (default):
    .\apply_2026-12-04_admin_caselist_caller_scope.ps1 -DbHost <host> -Port <port> -User <user>
      - saves the live bodies of et_admindashboard, et_admin_archivecase (3 cursors) and et_admindashboard_count to
        migrations\backup_2026-12-04_admin_caselist_live\   (this folder is the rollback)
      - compares the first two with the copies the migration was written against (sp-audit\sp\public)
      - changes nothing

  Step 2, apply (only when step 1 said the live bodies match):
    .\apply_2026-12-04_admin_caselist_caller_scope.ps1 -DbHost <host> -Port <port> -User <user> -Apply
      - repeats step 1, stops if anything differs
      - runs migrations\dev_etabella_tech_uuid_2026-12-04_admin_caselist_caller_scope.sql in one transaction
      - reads the two functions back and checks they carry the caller rule

The only database it will touch is etabella_tech_uuid: every psql call names it and a guard aborts on any other.
#>
param(
  [Parameter(Mandatory = $true)][string]$DbHost,
  [Parameter(Mandatory = $true)][int]$Port,
  [Parameter(Mandatory = $true)][string]$User,
  [switch]$Apply,
  [string]$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe',
  [string]$SslMode = 'require'
)

$ErrorActionPreference = 'Stop'
$Database = 'etabella_tech_uuid'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$migration = Join-Path $repo 'migrations\dev_etabella_tech_uuid_2026-12-04_admin_caselist_caller_scope.sql'
$backupDir = Join-Path $repo 'migrations\backup_2026-12-04_admin_caselist_live'
$guard = "DO `$g`$ BEGIN IF current_database() <> '$Database' THEN RAISE EXCEPTION 'ABORT wrong database %', current_database(); END IF; END `$g`$;"

$targets = @(
  @{ Name = 'et_admindashboard';    Sig = 'public.et_admindashboard(json, refcursor, refcursor, refcursor)';    Dump = 'sp-audit\sp\public\et_admindashboard.sql' },
  @{ Name = 'et_admin_archivecase'; Sig = 'public.et_admin_archivecase(json, refcursor, refcursor, refcursor)'; Dump = 'sp-audit\sp\public\et_admin_archivecase__1.sql' }
)

if (-not (Test-Path $Psql)) { throw "psql not found at $Psql (pass -Psql)" }
if (-not (Test-Path $migration)) { throw "Migration file not found: $migration" }

if (-not $env:PGPASSWORD) {
  $secure = Read-Host -AsSecureString "Password for $User on $DbHost (database $Database)"
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
  [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
}
$env:PGSSLMODE = $SslMode
$env:PGCLIENTENCODING = 'UTF8'

function Invoke-Sql([string]$Sql) {
  $out = & $Psql -h $DbHost -p $Port -U $User -d $Database -X -q -A -t -v ON_ERROR_STOP=1 -c $guard -c $Sql
  if ($LASTEXITCODE -ne 0) { throw "psql failed ($LASTEXITCODE) on: $Sql" }
  return ($out -join "`n")
}

# One comparable form: line ends, blank lines and trailing blanks do not count (a stored body may hold CR LF, and
# PowerShell splits psql output on either).
function Get-Normal([string]$Text) {
  (($Text -split '[\r\n]+') | ForEach-Object { $_.TrimEnd() } | Where-Object { $_ -ne '' }) -join "`n"
}

# Executable text only: SQL line comments and all white space removed. Two bodies equal in this form run the same SQL.
function Get-Code([string]$Text) {
  ((($Text -split '[\r\n]+') | ForEach-Object { $_ -replace '--.*$', '' }) -join '') -replace '\s+', ''
}

try {
  New-Item -ItemType Directory -Force $backupDir | Out-Null
  $same = $true

  foreach ($t in $targets) {
    $live = Invoke-Sql "SELECT pg_get_functiondef('$($t.Sig)'::regprocedure)"
    $file = Join-Path $backupDir "$($t.Name).live.sql"
    if ($live -match 'isSuper') {
      # After an apply the live body is the new one: it must never replace the rollback copy.
      Write-Host "backup left as it is  $file"
    } else {
      [IO.File]::WriteAllText($file, $live + ";`n", (New-Object Text.UTF8Encoding($false)))
      Write-Host "saved live body       $file"
    }
    $dump = [IO.File]::ReadAllText((Join-Path $repo $t.Dump))
    if ((Get-Normal $live) -eq (Get-Normal $dump)) {
      Write-Host "MATCH   $($t.Name): live = the copy the migration was written against"
    } elseif ((Get-Code $live) -eq (Get-Code $dump)) {
      Write-Host "MATCH   $($t.Name): live differs from the copy only in comments and spacing (same executable SQL)"
    } elseif ($live -match 'isSuper') {
      Write-Host "ALREADY APPLIED   $($t.Name): live already carries the caller rule"
      $same = $false
    } else {
      Write-Host "DIFFERENT   $($t.Name): live is not the copy the migration was written against. Compare $file with $($t.Dump)."
      $same = $false
    }
  }

  $count = Invoke-Sql "SELECT string_agg(pg_get_functiondef(p.oid), E';\n\n') FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = 'et_admindashboard_count'"
  $countFile = Join-Path $backupDir 'et_admindashboard_count.live.sql'
  [IO.File]::WriteAllText($countFile, $count + ";`n", (New-Object Text.UTF8Encoding($false)))
  Write-Host "saved live body       $countFile   (not changed by this migration; needed to draft its caller rule)"

  if (-not $Apply) {
    if ($same) { Write-Host "`nREAD ONLY CHECK DONE: live bodies match. Nothing was changed. Run again with -Apply to apply." }
    else { Write-Host "`nREAD ONLY CHECK DONE: NOT safe to apply as written (see above). Nothing was changed." }
    return
  }
  if (-not $same) { throw 'Not applied: the live bodies are not the ones the migration was written against. Nothing was changed.' }

  & $Psql -h $DbHost -p $Port -U $User -d $Database -X -q -v ON_ERROR_STOP=1 -c $guard -f $migration
  if ($LASTEXITCODE -ne 0) { throw "Migration failed ($LASTEXITCODE). It runs in one transaction, so nothing was changed." }

  foreach ($t in $targets) {
    $after = Invoke-Sql "SELECT pg_get_functiondef('$($t.Sig)'::regprocedure)"
    if ($after -notmatch 'isSuper' -or $after -notmatch '8632ee5c-e854-411c-b83d-c21656ad39ac') { throw "Applied, but $($t.Name) does not carry the caller rule. Check it by hand." }
    Write-Host "VERIFIED   $($t.Name) carries the caller rule"
  }
  Write-Host "`nAPPLIED to $Database. Rollback = run the two *.live.sql files in $backupDir."
}
finally {
  Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
}
