# Exports and outputs card, finding X1 (+X3), owner decision D8 (a): check and apply to etabella_tech_uuid
#   2026-12-13g_download_dedupe_per_person.up.sql
#
#   1. Check only (changes nothing; read-only session): prints the package procedure as deployed (which known version),
#      how many packages already have a holder who did not make them (count only), and the verdict.
#        powershell -ExecutionPolicy Bypass -File .\apply-download-dedupe-per-person-2026-12-13g.ps1
#   2. Apply (check again, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-download-dedupe-per-person-2026-12-13g.ps1 -Apply
#
# What the script does: patches download.et_insert_download_process(json, refcursor) (downloadapi POST startdownload)
# so that an existing case package is reused only for the member who made it and only with the same includes. Today it
# is handed to any member asking for the same section, with its creator's burned-in marks and reports. Same arguments
# and answers. It writes no data. Packages already shared stay shared (a separate, approved operation would remove those
# holder rows). No table, other function, column, index or trigger changes; the kit proves it with a fingerprint before
# and after (this one function left out). The rollback is 2026-12-13g_download_dedupe_per_person.down.sql (removes
# exactly the added lines; changes no data).
# The kit refuses another database, a missing procedure and any body that is not one of the six known versions; a
# refusal changes nothing. A script that fails is rolled back by itself. Run again once applied: writes nothing.
# Verdicts: ready (a known version), applied (this change), refuse (anything else).
#
# The database name is fixed here. Host, port, user and password are read from the back end's env file at run time and
# are never printed.
#
# -TestDatabase <name>: for a LOCAL scratch server only (127.0.0.1, -TestPort, default 25433, trust login, names starting
# etabella_scratch_; the env file is not read). Never used for production.
param(
    [switch]$Apply,
    [string]$TestDatabase,
    [int]$TestPort = 25433,
    [string]$EnvFile = 'D:\etabella tech\etabella_backend-tech\.env.development'
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$UpFile = '2026-12-13g_download_dedupe_per_person.up.sql'
if (-not (Test-Path $Psql)) { throw "psql not found at $Psql" }
if (-not (Test-Path (Join-Path $Here $UpFile))) { throw "Missing $UpFile" }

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
    $tmp = Join-Path $env:TEMP ('dd13g-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed. Nothing was changed by this query." }
    return "$($out[0])".Trim()
}

$VerdictSql = @'
SELECT CASE
  WHEN to_regprocedure('download.et_insert_download_process(json, refcursor)') IS NULL THEN 'refuse'
  WHEN (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('download.et_insert_download_process(json, refcursor)')) IN ('a2f796c4fc6a1b8c8ee1f7e617022a52', '15ccf8803c0feb4edae197509b8a2c08', 'ad96b9e314ef770761531e3892a9f454', 'c8481b6444d16b83be889d0570abaf64', '1119e2ac713ab5afe412906c5f6ca5bf', '168a5973294a28ac0bc9e9c62a57ab56') THEN 'applied'
  WHEN (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('download.et_insert_download_process(json, refcursor)')) IN ('c8f6bea8a97928ac8583f155b25b4d77', 'bd65529f06cb97b22e504fff08d4bcd1', '28fcd9e21a65a1a1b092d16baac04562', 'b61296bec0d0db432b484c731959a8b1', 'b94efbdf5604ab529313331e14ffab2a', '33ad4be7b057b28c41c98911a5a3ec69') THEN 'ready'
  ELSE 'refuse'
END;
'@
$ShowSql = @'
SELECT p.oid::regprocedure AS procedure, md5(replace(p.prosrc, chr(13), '')) AS body_md5, p.prosrc LIKE '%2026-12-13g%' AS has_change,
       p.prosrc LIKE '%jIncludeVal%' AS reads_includes, p.prosrc LIKE '%bForceNew%' AS has_force_new
  FROM pg_proc p WHERE p.oid = to_regprocedure('download.et_insert_download_process(json, refcursor)');
'@
# Count only (no ids, no names): packages that already have a holder who did not make them. Left as they are.
$SharedSql = @'
SELECT CASE WHEN to_regclass('download."Users"') IS NULL OR to_regclass('download."ProcessMaster"') IS NULL
  THEN 'package tables not found'
  ELSE 'packages held by someone who did not make them: '
    || (SELECT count(DISTINCT u."nDPid") FROM download."Users" u JOIN download."ProcessMaster" p ON p."nDPid" = u."nDPid"
         WHERE u."dDelDt" IS NULL AND p."dDelDt" IS NULL AND u."nUserid" IS DISTINCT FROM p."nCreateId")
    || ' (left as they are)'
END;
'@
# What must not move: every other function body of the download and public schemas, and every column, index and trigger.
$Fingerprint = @'
SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
  SELECT 'f ' || p.oid::regprocedure::text || ' ' || md5(p.prosrc) AS x
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname IN ('public', 'download') AND p.oid IS DISTINCT FROM to_regprocedure('download.et_insert_download_process(json, refcursor)')
  UNION ALL
  SELECT 'c ' || table_schema || '.' || table_name || '.' || column_name || ' ' || data_type || ' ' || is_nullable || ' ' || COALESCE(column_default, '')
    FROM information_schema.columns WHERE table_schema IN ('public', 'download')
  UNION ALL
  SELECT 'i ' || schemaname || '.' || tablename || ' ' || indexdef FROM pg_indexes WHERE schemaname IN ('public', 'download')
  UNION ALL
  SELECT 'x ' || t.tgrelid::regclass::text || ' ' || t.tgname || ' ' || t.tgenabled::text FROM pg_trigger t WHERE NOT t.tgisinternal
) s;
'@

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ShowSql @('-A', '-F', ' | ')
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
Write-Host (Get-SqlValue $SharedSql)
$V = Get-SqlValue $VerdictSql
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host '2026-12-13g is ALREADY applied. Nothing to do.' }
elseif ($V -eq 'ready')   { Write-Host 'READY to apply: a case package will be reused only for the member who made it, with the same includes.' }
else                      { Write-Host 'NOT SAFE TO APPLY (the procedure is missing or its body is not one of the six known versions). Send this output to Claude.' }

if (-not $Apply) { Write-Host "`nCheck only. Nothing was changed."; Clear-Secrets; exit 0 }
if ($V -eq 'applied') { Clear-Secrets; Write-Host 'Nothing applied.'; exit 0 }
if ($V -ne 'ready') { Stop-Kit 'Not applying: the database is not in the expected state. Nothing was changed.' }
$Before = Get-SqlValue $Fingerprint

# ---- 2. Apply (one transaction; its own guards run first; a refusal changes nothing) ------------------------------------
Set-Writable
Write-Host "`n== Applying: $UpFile =="
& $Psql @Common -f (Join-Path $Here $UpFile)
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The migration failed and was rolled back by itself. Send the message above to Claude.' }
Set-ReadOnly
if ((Get-SqlValue $VerdictSql) -ne 'applied') { Stop-Kit 'After-check failed: the procedure does not carry the change. Send this output to Claude.' }
if ((Get-SqlValue $Fingerprint) -ne $Before) { Stop-Kit 'After-check failed: another function, column, index or trigger moved. Send this output to Claude.' }

# ---- 3. After (read-only) -----------------------------------------------------------------------------------------------
Write-Host "`n== After =="
Invoke-SqlText $ShowSql @('-A', '-F', ' | ')
Clear-Secrets
Write-Host 'Applied 2026-12-13g: a case package is now reused only for the member who made it, with the same includes. Everything else unchanged (fingerprint matched).'
Write-Host 'No build needed for this script.'
