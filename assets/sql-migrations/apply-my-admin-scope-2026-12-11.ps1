# Role layouts + the Case card: check and apply to etabella_tech_uuid (eTabella 3.0 database)
#   2026-12-11a_my_admin_scope.up.sql
#
#   1. Check only (changes nothing; read-only session):
#        powershell -ExecutionPolicy Bypass -File .\apply-my-admin-scope-2026-12-11.ps1
#   2. Apply (check again, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-my-admin-scope-2026-12-11.ps1 -Apply
#
# What the script does: creates five NEW read-only functions (et_my_case_catalogue, et_my_case_allows, et_my_admin_cases,
# et_pm_my_admin, et_pm_my_catalogue). No table, row or existing function is changed, so there is nothing to back up; the
# kit proves it with a fingerprint of every other function, column, index and trigger of the public schema before and
# after. (The migration has no INSERT, UPDATE or DELETE, so the schema is what it could change.)
# The kit refuses another database, a database without 2026-12-05 / 2026-12-10b / 2026-12-10f, and any half-done or
# hand-changed state; a refusal changes nothing. A script that fails is rolled back by itself. Run again once applied:
# writes nothing.
# Verdicts: ready (prerequisites there, none of the five functions), applied (the five with this script's bodies),
# refuse (anything else).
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
$UpFile = '2026-12-11a_my_admin_scope.up.sql'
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
    $tmp = Join-Path $env:TEMP ('mas-' + [guid]::NewGuid().ToString('N') + '.sql')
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
    OR to_regclass('public."UserCatalogueOverride"') IS NULL
    OR to_regclass('public."TeamCatalogueOverride"') IS NULL
    OR to_regclass('public."UserPermission"') IS NULL
    OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = 'CaseMaster' AND column_name = 'isArchived')
    OR to_regprocedure('public.et_case_role_on(uuid, uuid)') IS NULL
    OR to_regprocedure('public.et_role_base(uuid)') IS NULL
    OR to_regprocedure('public.et_case_access_ended(uuid, uuid)') IS NULL THEN 'refuse'
  ELSE (SELECT CASE WHEN count(p.oid) = 0 THEN 'ready'
                    WHEN count(p.oid) = 5 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) THEN 'applied'
                    ELSE 'refuse' END
          FROM (VALUES ('public.et_my_case_catalogue(uuid, uuid)',      '9ed268ea0d9eddad35e455a2086fbaa4'),
                       ('public.et_my_case_allows(uuid, uuid, text)',   'b2ccf475b7b7df65ba0e3be602e06b67'),
                       ('public.et_my_admin_cases(uuid)',               'cad038de2e52e4af299dcb1af02db0eb'),
                       ('public.et_pm_my_admin(json, refcursor)',       '94e7dfd0fe6f93a50aeb7a696344eebf'),
                       ('public.et_pm_my_catalogue(json, refcursor)',   '658f0e6b9c4ea388e004e0b824f80351')) f(sig, own)
          LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig))
END;
'@
function Get-Verdict { return (Get-SqlValue $VerdictSql) }
# What must not move: every other function body, column, index and trigger of the public schema.
$FingerprintSql = @'
SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
  SELECT 'f ' || p.oid::regprocedure::text || ' ' || md5(p.prosrc) AS x
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname NOT IN ('et_my_case_catalogue', 'et_my_case_allows', 'et_my_admin_cases', 'et_pm_my_admin', 'et_pm_my_catalogue')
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
SELECT f.name AS new_function, p.oid IS NOT NULL AS present
  FROM (VALUES ('et_my_case_catalogue', 'public.et_my_case_catalogue(uuid, uuid)'),
               ('et_my_case_allows',    'public.et_my_case_allows(uuid, uuid, text)'),
               ('et_my_admin_cases',    'public.et_my_admin_cases(uuid)'),
               ('et_pm_my_admin',       'public.et_pm_my_admin(json, refcursor)'),
               ('et_pm_my_catalogue',   'public.et_pm_my_catalogue(json, refcursor)')) f(name, sig)
  LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
'@

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ReportSql
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
$V = Get-Verdict
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host 'The admin scope functions are ALREADY there. Nothing to do.' }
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
if ((Get-Verdict) -ne 'applied') { Stop-Kit 'After-check failed: the functions are not in the expected final state. Send this output to Claude.' }
$After = Get-SqlValue $FingerprintSql
if ($After -ne $Before) { Stop-Kit 'After-check failed: another function, column, index or trigger moved. Send this output to Claude.' }

# ---- 3. After (read-only) -----------------------------------------------------------------------------------------------
Write-Host "`n== After =="
Invoke-SqlText $ReportSql
Clear-Secrets
Write-Host 'Applied 2026-12-11a. Every other function, column, index and trigger unchanged (fingerprint matched).'
Write-Host 'Old coreapi ignores the new functions. Next: deploy the new coreapi build, then upload the front-end build.'
