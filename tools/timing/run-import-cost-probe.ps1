<#
.SYNOPSIS
  Read-only probe of what a case member import costs in realtime entry checks, on the production database
  etabella_tech_uuid. Run by the owner (Claude does not read the .env files).

.DESCRIPTION
  Plan: eTabella angular 21\docs\superpowers\plans\2026-12-11-case-users-import-timing.md, Task 2.

  Reads DB_HOST, DB_PORT, DB_USERNAME and DB_PASSWORD from the env file (commented lines are ignored; a key that is
  set on two uncommented lines is refused), never prints the password, and runs 2026-12-11-import-cost-probe.sql with
  psql against etabella_tech_uuid only, with the session forced read-only. The probe itself refuses any other
  database, runs in a READ ONLY transaction and writes nothing. It takes under a minute.

  Output: D:\sec0\timing\probe-<yyyyMMdd-HHmm>.txt - counts, ids, timings, query plans and table names
  (no names, no emails). Send that file to Claude.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File "D:\sec0\be-bulkadd\tools\timing\run-import-cost-probe.ps1"

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File "D:\sec0\be-bulkadd\tools\timing\run-import-cost-probe.ps1" -WhatIf
  Shows the host, port, user and database it would use, and stops.
#>
param(
  [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development',
  [string]$OutDir = 'D:\sec0\timing',
  # Tests only: a scratch database and no SSL on the local throwaway cluster. Leave both alone for the real run.
  [string]$Database = 'etabella_tech_uuid',
  [ValidateSet('require', 'disable')][string]$SslMode = 'require',
  [string]$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe',
  [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
$Probe = Join-Path $PSScriptRoot '2026-12-11-import-cost-probe.sql'

function Read-DbSettings([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { throw "Env file not found: $Path" }
  $want = @('DB_HOST', 'DB_PORT', 'DB_USERNAME', 'DB_PASSWORD')
  $found = @{}
  foreach ($line in Get-Content -LiteralPath $Path) {
    $t = $line.Trim()
    if ($t -eq '' -or $t.StartsWith('#')) { continue }
    if ($t.StartsWith('export ')) { $t = $t.Substring(7).Trim() }
    $i = $t.IndexOf('=')
    if ($i -lt 1) { continue }
    $key = $t.Substring(0, $i).Trim()
    if ($want -notcontains $key) { continue }
    $val = $t.Substring($i + 1).Trim()
    if ($val.Length -ge 2 -and (($val[0] -eq '"' -and $val[-1] -eq '"') -or ($val[0] -eq "'" -and $val[-1] -eq "'"))) {
      $val = $val.Substring(1, $val.Length - 2)
    } elseif ($val -match '^(.*?)\s+#') {
      $val = $Matches[1]   # "value  # comment", as dotenv reads it
    }
    if ($found.ContainsKey($key)) {
      throw "$key is set on more than one uncommented line in $Path. Leave one and run again."
    }
    $found[$key] = $val
  }
  foreach ($k in $want) {
    if (-not $found[$k]) { throw "$k is missing in $Path." }
  }
  return $found
}

function Format-Arg([string]$a) { '"' + ($a -replace '"', '\"') + '"' }

if ($Database -eq 'etabella.com.uuid') { throw 'Refused: etabella.com.uuid is never a target of this probe.' }
if (-not (Test-Path -LiteralPath $Probe)) { throw "Probe not found: $Probe" }

$db = Read-DbSettings $EnvFile
Write-Host ("Target: host={0} port={1} user={2} database={3} (read-only)" -f $db.DB_HOST, $db.DB_PORT, $db.DB_USERNAME, $Database)
if ($WhatIf) {
  Write-Host 'WhatIf: nothing was run.'
  return
}
if (-not (Test-Path -LiteralPath $Psql)) { throw "psql not found: $Psql" }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$out = Join-Path $OutDir "probe-$stamp.txt"
$err = Join-Path $OutDir "probe-$stamp.messages.txt"

$names = @('PGPASSWORD', 'PGSSLMODE', 'PGOPTIONS', 'PGAPPNAME', 'PGCONNECT_TIMEOUT')
$saved = @{}
foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
$started = Get-Date
try {
  [Environment]::SetEnvironmentVariable('PGPASSWORD', $db.DB_PASSWORD, 'Process')
  [Environment]::SetEnvironmentVariable('PGSSLMODE', $SslMode, 'Process')
  [Environment]::SetEnvironmentVariable('PGOPTIONS', '-c default_transaction_read_only=on', 'Process')
  [Environment]::SetEnvironmentVariable('PGAPPNAME', 'etabella-import-cost-probe', 'Process')
  [Environment]::SetEnvironmentVariable('PGCONNECT_TIMEOUT', '15', 'Process')
  $argv = @('-X', '-h', $db.DB_HOST, '-p', $db.DB_PORT, '-U', $db.DB_USERNAME, '-d', $Database,
            '-v', "expect_db=$Database", '-f', $Probe) | ForEach-Object { Format-Arg $_ }
  $p = Start-Process -FilePath $Psql -ArgumentList $argv -NoNewWindow -Wait -PassThru `
                     -RedirectStandardOutput $out -RedirectStandardError $err
  $code = $p.ExitCode
} finally {
  foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n], 'Process') }
}

# One file to send: the results, then psql's messages (the timing lines are NOTICEs, which psql writes there).
Add-Content -LiteralPath $out -Value "`r`n== psql messages (timings are the 'pass:' and 'ended:' lines)"
Get-Content -LiteralPath $err | Add-Content -LiteralPath $out
Remove-Item -LiteralPath $err
$secs = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)

if ($code -eq 0) {
  Write-Host "Done in $secs s. Send this file to Claude: $out"
} else {
  Write-Warning "psql ended with code $code after $secs s; nothing was written to the database. See $out"
}
exit $code
