# Case Users Import / Export: check and apply to etabella_tech_uuid (eTabella 3.0 database)
#   2026-12-10g_case_members_bulk_add.up.sql
#
#   1. Check only (changes nothing; read-only session):
#        powershell -ExecutionPolicy Bypass -File .\apply-case-members-bulk-add-2026-12-10.ps1
#   2. Apply (check again, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-case-members-bulk-add-2026-12-10.ps1 -Apply
#
# What the script does: creates one NEW, empty table ("CaseMemberImportLog", one row per real import) and two NEW
# functions (et_case_members_bulk_add, et_case_members_export). No existing table, row or function is changed, so there
# is nothing to back up; the kit proves it with a fingerprint of every other function, column, index and trigger of the
# public schema before and after. (A data fingerprint would move with the app's own saves during the run; the migration
# has no INSERT, UPDATE or DELETE, so the schema is what it could change.)
# The kit refuses another database, a database without the case access limit, 2026-12-08b .. 2026-12-08d and
# 2026-12-10f, and any half-done or hand-changed state; a refusal changes nothing. A script that fails is rolled back by
# itself. Run again once applied: writes nothing.
# Verdicts: ready (prerequisites there, nothing of this script, or again after its rollback, which keeps the log table),
# applied (this script's two bodies and log table), refuse (anything else).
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
$UpFile = '2026-12-10g_case_members_bulk_add.up.sql'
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
    $tmp = Join-Path $env:TEMP ('cmb-' + [guid]::NewGuid().ToString('N') + '.sql')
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
  WHEN to_regclass('public."TeamRelation"') IS NULL OR to_regclass('public."TeamMaster"') IS NULL
    OR to_regclass('public."RoleMaster"') IS NULL OR to_regclass('public."CaseRole"') IS NULL
    OR to_regclass('public."CaseMaster"') IS NULL OR to_regclass('public."UserMaster"') IS NULL
    OR to_regclass('public."UserPermission"') IS NULL OR to_regclass('public."UserPermissionOverride"') IS NULL
    OR to_regclass('public."TeamPermissionOverride"') IS NULL OR to_regclass('public."UserCatalogueOverride"') IS NULL
    OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation'
                      AND column_name = 'dAccessEnd' AND data_type = 'timestamp with time zone')
    OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamMaster'
                      AND column_name = 'nDefaultRoleid')
    OR to_regprocedure('public.et_case_role_allowed(uuid, uuid)') IS NULL
    OR to_regprocedure('public.et_case_access_ended(uuid, uuid)') IS NULL
    OR to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NULL
    OR to_regprocedure('public.et_team_default_role(uuid, uuid)') IS NULL
    OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NULL
    OR to_regprocedure('public.et_role_base(uuid)') IS NULL
    OR to_regprocedure('public.et_perm_recompute(uuid, uuid[], integer[])') IS NULL THEN 'refuse'
  ELSE (SELECT CASE WHEN count(p.oid) = 0 AND (to_regclass('public."CaseMemberImportLog"') IS NULL OR o.own) THEN 'ready'
                    WHEN count(p.oid) = 2 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) AND o.own
                    THEN 'applied' ELSE 'refuse' END
          FROM (VALUES ('public.et_case_members_bulk_add(json, refcursor)', '9e3da31801768ff5718c0e5eea07dd20'),
                       ('public.et_case_members_export(json, refcursor)',   'c522ce40181a41ea126893a58b7e5980')) f(sig, own)
          LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig)
         CROSS JOIN (SELECT COALESCE((SELECT string_agg(column_name || ' ' || data_type || CASE WHEN is_nullable = 'NO' THEN ' NN' ELSE '' END, ', ' ORDER BY ordinal_position)
                                        FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'CaseMemberImportLog')
                                     = 'nLogid uuid NN, nCaseid uuid NN, nMasterid uuid NN, cRequestId uuid NN, cFile text, nRows integer NN, nAdded integer NN, jRows jsonb NN, dCreateDt timestamp with time zone NN', false) AS own) o
         GROUP BY o.own)
END;
'@
function Get-Verdict { return (Get-SqlValue $VerdictSql) }
# What must not move: every other function body, column, index and trigger of the public schema.
$FingerprintSql = @'
SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
  SELECT 'f ' || p.oid::regprocedure::text || ' ' || md5(p.prosrc) AS x
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname NOT IN ('et_case_members_bulk_add', 'et_case_members_export')
  UNION ALL
  SELECT 'c ' || table_name || '.' || column_name || ' ' || data_type || ' ' || is_nullable || ' ' || COALESCE(column_default, '')
    FROM information_schema.columns WHERE table_schema = 'public' AND table_name <> 'CaseMemberImportLog'
  UNION ALL
  SELECT 'i ' || tablename || ' ' || indexdef FROM pg_indexes WHERE schemaname = 'public' AND tablename <> 'CaseMemberImportLog'
  UNION ALL
  SELECT 't ' || t.tgrelid::regclass::text || ' ' || t.tgname || ' ' || t.tgenabled::text FROM pg_trigger t
   WHERE NOT t.tgisinternal AND t.tgrelid::regclass::text <> '"CaseMemberImportLog"'
) s;
'@
$ReportSql = @'
SELECT f.name AS new_function, p.oid IS NOT NULL AS present
  FROM (VALUES ('et_case_members_bulk_add', 'public.et_case_members_bulk_add(json, refcursor)'),
               ('et_case_members_export', 'public.et_case_members_export(json, refcursor)')) f(name, sig)
  LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
SELECT to_regclass('public."CaseMemberImportLog"') IS NOT NULL AS log_table_present,
       CASE WHEN to_regclass('public."CaseMemberImportLog"') IS NULL THEN NULL
            ELSE (xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM public."CaseMemberImportLog"', false, true, '')))[1]::text::int END AS log_rows;
'@

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ReportSql
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
$V = Get-Verdict
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host 'Case Users Import / Export is ALREADY there. Nothing to do.' }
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
Write-Host 'Applied 2026-12-10g. Every other function, column, index and trigger unchanged (fingerprint matched).'
Write-Host 'Old coreapi ignores the new functions. Next: deploy the new coreapi build, then upload the front-end build.'
