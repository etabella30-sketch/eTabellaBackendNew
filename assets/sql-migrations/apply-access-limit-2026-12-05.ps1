# Per-case access limit: check, back up and apply 2026-12-05_case_access_limit.up.sql to etabella_tech_uuid
# (eTabella 3.0 database). This migration MUST be on the database BEFORE any back-end app built from
# fix/rt-qa-2026-10-28 (HEAD 388f7fbc or later) is deployed: coreapi and realtime-server call its functions.
#
#   1. Check only (changes nothing; read-only session). Run this first and send the output to Claude:
#        powershell -ExecutionPolicy Bypass -File .\apply-access-limit-2026-12-05.ps1
#   2. Apply (check again, back up, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-access-limit-2026-12-05.ps1 -Apply
#      If the check finds SymmetricDS active, -Apply refuses unless you also pass -SymmetricDsChecked after you
#      have confirmed that every SymmetricDS node is stopped or also receives the column (see RELEASE-2026-12-05.md).
#
# The database name is fixed here. Host, port, user and password are read from ..\..\.env.development at run time
# (as in apply-roles-2026-12-04.ps1) and are never printed. The migration deletes and changes no existing row: it adds
# one nullable column (TeamRelation."dAccessEnd", no default, no table rewrite), creates six functions and replaces
# rt_entry_eligible under a hash guard. It refuses to run on another database.
#
# -TestDatabase <name>: for Claude's test on the LOCAL scratch server only (127.0.0.1:25433, trust login, names starting
# etabella_scratch_). Never used for production.
param(
    [switch]$Apply,
    [switch]$SymmetricDsChecked,
    [string]$TestDatabase
)

$ErrorActionPreference = 'Stop'
$Here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$UpFile  = Join-Path $Here '2026-12-05_case_access_limit.up.sql'
$Psql    = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
if (-not (Test-Path $Psql))   { throw "psql not found at $Psql" }
if (-not (Test-Path $UpFile)) { throw "Missing $UpFile" }

if ($TestDatabase) {
    if ($TestDatabase -notmatch '^etabella_scratch_[a-z0-9_]+$') { throw 'TestDatabase must be an etabella_scratch_* database' }
    $Db = $TestDatabase; $DbHost = '127.0.0.1'; $DbPort = '25433'; $DbUser = 'postgres'
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    $env:PGSSLMODE = 'disable'
    # The migration's database guard accepts a scratch database only when this session setting names it.
    $Guard = "-c etabella.expected_database=$TestDatabase"
} else {
    $Db      = 'etabella_tech_uuid'
    $EnvFile = Join-Path $Here '..\..\.env.development'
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
    $Guard = ''
}

Write-Host "Target: database $Db on $DbHost port $DbPort as $DbUser"
$Common = @('-h', $DbHost, '-p', $DbPort, '-U', $DbUser, '-d', $Db, '-X', '-v', 'ON_ERROR_STOP=1')

function Set-ReadOnly { $env:PGOPTIONS = ("-c default_transaction_read_only=on $Guard").Trim() }
function Set-Writable { if ($Guard) { $env:PGOPTIONS = $Guard } else { Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue } }
function Clear-Secrets { Remove-Item Env:PGPASSWORD, Env:PGOPTIONS -ErrorAction SilentlyContinue }
function Stop-Kit([string]$Message) { Clear-Secrets; throw $Message }

function Invoke-SqlText([string]$Sql, [string[]]$Extra = @()) {
    $tmp = Join-Path $env:TEMP ('acl-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
# One value from a one-row, one-column query (unaligned, tuples only).
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed: $Sql. Nothing was changed." }
    return "$($out[0])".Trim()
}

$NewFunctions = "'et_case_access_ended','et_case_access_state','et_case_accesslimit_list','et_case_accesslimit_set','et_user_endedcases','et_admin_userlist'"

$ReportSql = @"
SELECT current_database() AS db, current_user AS usr, version() AS server;
SELECT 'rt_entry_eligible(uuid, uuid)' AS function,
       CASE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g')))
            WHEN 'f0eddd92ad935de68125876e624814e7' THEN 'previous body (2026-10-08): ready for first apply'
            WHEN 'af60cdb4388927e6dc697367c7a73529' THEN 'already the access-limit body'
            ELSE 'DRIFT: ' || md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) END AS state
  FROM (SELECT 1) one LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.rt_entry_eligible(uuid, uuid)');
SELECT n.proname AS new_function, CASE WHEN p.oid IS NULL THEN 'missing' ELSE 'present' END AS state
  FROM unnest(ARRAY[$NewFunctions]) AS n(proname)
  LEFT JOIN pg_proc p ON p.proname = n.proname AND p.pronamespace = 'public'::regnamespace
 ORDER BY 1;
SELECT COALESCE((SELECT data_type FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'TeamRelation' AND column_name = 'dAccessEnd'), 'missing')
       AS "TeamRelation.dAccessEnd";
SELECT count(*) AS teamrelation_rows FROM public."TeamRelation";
SELECT t.tgname AS teamrelation_trigger,
       CASE t.tgenabled WHEN 'D' THEN 'disabled' WHEN 'O' THEN 'enabled' WHEN 'R' THEN 'replica only' WHEN 'A' THEN 'always' END AS enabled
  FROM pg_trigger t WHERE t.tgrelid = 'public."TeamRelation"'::regclass AND NOT t.tgisinternal ORDER BY 1;
SELECT n.nspname || '.' || c.relname AS symmetricds_table
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind = 'r' AND c.relname IN ('sym_node', 'sym_node_host', 'sym_outgoing_batch') ORDER BY 1;
SELECT 'UserCaseHighlightPrefs (2026-11-23 migration, NOT applied by this kit)' AS other_migration,
       CASE WHEN to_regclass('public."UserCaseHighlightPrefs"') IS NULL THEN 'missing' ELSE 'present' END AS state;
"@

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ReportSql
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }

$RtState = Get-SqlValue @"
SELECT COALESCE((SELECT CASE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g')))
                         WHEN 'f0eddd92ad935de68125876e624814e7' THEN 'previous'
                         WHEN 'af60cdb4388927e6dc697367c7a73529' THEN 'applied' ELSE 'drift' END
                   FROM pg_proc p WHERE p.oid = to_regprocedure('public.rt_entry_eligible(uuid, uuid)')), 'missing');
"@
$PresentNew = Get-SqlValue "SELECT count(DISTINCT p.proname) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ($NewFunctions);"
$Column     = Get-SqlValue "SELECT COALESCE((SELECT data_type FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation' AND column_name = 'dAccessEnd'), 'missing');"
# SymmetricDS counts as active when its node-host table exists and any node sent a heartbeat in the last 24 hours.
$SymTable   = Get-SqlValue "SELECT COALESCE((SELECT quote_ident(n.nspname) || '.' || quote_ident(c.relname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE c.relkind = 'r' AND c.relname = 'sym_node_host' LIMIT 1), '');"
$SymActive  = 'no'
if ($SymTable) {
    $SymActive = Get-SqlValue "SELECT CASE WHEN max(heartbeat_time) > now() - interval '24 hours' THEN 'yes' ELSE 'no' END FROM $SymTable;"
    $SymLast   = Get-SqlValue "SELECT COALESCE(max(heartbeat_time)::text, 'never') FROM $SymTable;"
    Write-Host "SymmetricDS node-host table $SymTable, last heartbeat: $SymLast (active in last 24 h: $SymActive)"
} else {
    Write-Host 'SymmetricDS: no sym_node_host table (no engine has used this database)'
}

$Verdict = if ($RtState -eq 'applied' -and $Column -eq 'timestamp with time zone' -and $PresentNew -eq '6') { 'already-applied' }
           elseif ($RtState -eq 'previous' -and $PresentNew -eq '0' -and $Column -eq 'missing') { 'ready' }
           else { 'refuse' }
Write-Host "`nrt_entry_eligible: $RtState; new functions present: $PresentNew of 6; dAccessEnd column: $Column"
switch ($Verdict) {
    'already-applied' { Write-Host 'Verdict: the access-limit migration is ALREADY APPLIED. Nothing to do.' }
    'ready'           { Write-Host 'Verdict: READY for the first apply.' }
    default           { Write-Host 'Verdict: NOT SAFE TO APPLY (unexpected state above). Send this output to Claude.' }
}

if (-not $Apply) {
    Write-Host "`nCheck only. Nothing was changed. Send this output to Claude before running with -Apply."
    Clear-Secrets
    exit 0
}
if ($Verdict -eq 'already-applied') { Clear-Secrets; Write-Host 'Nothing applied.'; exit 0 }
if ($Verdict -ne 'ready') { Stop-Kit 'Not applying: the database is not in the expected state. Nothing was changed.' }
if ($SymActive -eq 'yes' -and -not $SymmetricDsChecked) {
    Stop-Kit 'Not applying: SymmetricDS looks active. Confirm the nodes (RELEASE-2026-12-05.md, step 1), then add -SymmetricDsChecked. Nothing was changed.'
}

# ---- 2. Back-up (still read-only): the live rt_entry_eligible and the TeamRelation column list ---------------------------
$Stamp  = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$Backup = Join-Path $Here "backup-access-limit-$Stamp.sql"
$BackupSql = @"
SELECT '-- Back-up before 2026-12-05_case_access_limit.up.sql on ' || current_database() || ' at ' || now()::text;
SELECT '-- TeamRelation columns: ' || string_agg(column_name || ' ' || data_type, ', ' ORDER BY ordinal_position)
  FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation';
SELECT pg_get_functiondef(to_regprocedure('public.rt_entry_eligible(uuid, uuid)')) || ';';
"@
Invoke-SqlText $BackupSql @('-At', '-o', $Backup)
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Backup) -or (Get-Item $Backup).Length -lt 300) {
    Stop-Kit 'The back-up failed. Nothing was changed.'
}
Write-Host "Back-up of rt_entry_eligible and the TeamRelation column list: $Backup"

# ---- 3. Apply (one transaction; the file's own guards run first; a refusal changes nothing) --------------------------------
Set-Writable
Write-Host "`n== Applying 2026-12-05_case_access_limit.up.sql =="
& $Psql @Common -f $UpFile
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The migration failed and was rolled back. Nothing was changed. Send the message above to Claude.' }

# ---- 4. After (read-only) ---------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== After =="
$After = Get-SqlValue @"
SELECT (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.rt_entry_eligible(uuid, uuid)')) = 'af60cdb4388927e6dc697367c7a73529'
   AND (SELECT count(DISTINCT p.proname) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ($NewFunctions)) = 6
   AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation' AND column_name = 'dAccessEnd' AND data_type = 'timestamp with time zone');
"@
$Limited = Get-SqlValue 'SELECT count(*) FROM public."TeamRelation" WHERE "dAccessEnd" IS NOT NULL;'
$Rows    = Get-SqlValue 'SELECT count(*) FROM public."TeamRelation";'
Clear-Secrets
if ($After -ne 't') { throw 'After-check failed: the database is not in the expected final state. Send this output to Claude.' }
Write-Host "Applied. rt_entry_eligible updated, 6 functions present, TeamRelation.dAccessEnd added. TeamRelation rows: $Rows; rows with an end date: $Limited (expected 0)."
Write-Host 'Next: RELEASE-2026-12-05.md step 3 (deploy the back-end apps).'
