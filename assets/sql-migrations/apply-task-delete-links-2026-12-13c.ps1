# Workspace card, finding W6, owner option (a): check and apply to etabella_tech_uuid (eTabella 3.0 database)
#   2026-12-13c_task_delete_links.up.sql
#
#   1. Check only (changes nothing; read-only session): prints the task delete procedure as deployed, how many fact and
#      document links already point at deleted tasks (count only), and the verdict.
#        powershell -ExecutionPolicy Bypass -File .\apply-task-delete-links-2026-12-13c.ps1
#   2. Apply (check again, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-task-delete-links-2026-12-13c.ps1 -Apply
#
# What the script does: replaces the body of public.et_task_delete(json, refcursor) (coreapi task/taskdelete, creator
# only) so that deleting a task also deletes that task's fact links (FMTasks) and document links (BDTasks). Same
# arguments and answers. It changes no data when applied: links are removed only later, when a creator deletes a task.
# Links already left behind by earlier deletes stay (removing them would be a separate, approved operation). No table,
# other function, column, index or trigger changes; the kit proves it with a fingerprint before and after (this one
# function left out). The rollback is 2026-12-13c_task_delete_links.down.sql (puts the 2026-09-30 body back; changes no
# data; links removed while 13c was live are not restored).
# The kit refuses another database, a missing function and any body other than the 2026-09-30 one; a refusal changes
# nothing. A script that fails is rolled back by itself. Run again once applied: writes nothing.
# Verdicts: ready (the 2026-09-30 body), applied (this change), refuse (anything else).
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
$UpFile = '2026-12-13c_task_delete_links.up.sql'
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
    $tmp = Join-Path $env:TEMP ('td13c-' + [guid]::NewGuid().ToString('N') + '.sql')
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
  WHEN to_regprocedure('public.et_task_delete(json, refcursor)') IS NULL THEN 'refuse'
  WHEN (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)')) = '9dbc7bc5de15442eafe768f9462cf46c' THEN 'applied'
  WHEN (SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)')) = '850bb47ab0e5911398c3cc8db9f2a5a0' THEN 'ready'
  ELSE 'refuse'
END;
'@
$ShowSql = @'
SELECT p.oid::regprocedure AS procedure, md5(replace(p.prosrc, chr(13), '')) AS body_md5, p.prosrc LIKE '%2026-12-13c%' AS has_change,
       p.prosrc ILIKE '%delete from "FMTasks"%' AS deletes_fact_links, p.prosrc ILIKE '%delete from "BDTasks"%' AS deletes_document_links
  FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_task_delete(json, refcursor)');
'@
# Count only (no ids, no content): links that already point at a task that no longer exists. Left as they are.
$LeftBehindSql = @'
SELECT CASE WHEN to_regclass('public."FMTasks"') IS NULL OR to_regclass('public."BDTasks"') IS NULL OR to_regclass('public."TaskMaster"') IS NULL
  THEN 'link tables not found'
  ELSE 'fact links to deleted tasks: ' || (SELECT count(*) FROM public."FMTasks" x WHERE NOT EXISTS (SELECT 1 FROM public."TaskMaster" t WHERE t."nTaskid" = x."nTaskid"))
    || ', document links to deleted tasks: ' || (SELECT count(*) FROM public."BDTasks" x WHERE NOT EXISTS (SELECT 1 FROM public."TaskMaster" t WHERE t."nTaskid" = x."nTaskid"))
    || ' (left as they are)'
END;
'@
# What must not move: every other function body of the public schema, and every column, index and trigger.
$Fingerprint = @'
SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (
  SELECT 'f ' || p.oid::regprocedure::text || ' ' || md5(p.prosrc) AS x
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.oid IS DISTINCT FROM to_regprocedure('public.et_task_delete(json, refcursor)')
  UNION ALL
  SELECT 'c ' || table_name || '.' || column_name || ' ' || data_type || ' ' || is_nullable || ' ' || COALESCE(column_default, '')
    FROM information_schema.columns WHERE table_schema = 'public'
  UNION ALL
  SELECT 'i ' || tablename || ' ' || indexdef FROM pg_indexes WHERE schemaname = 'public'
  UNION ALL
  SELECT 'x ' || t.tgrelid::regclass::text || ' ' || t.tgname || ' ' || t.tgenabled::text FROM pg_trigger t WHERE NOT t.tgisinternal
) s;
'@

# ---- 1. Read-only check ------------------------------------------------------------------------------------------------
Set-ReadOnly
Write-Host "`n== Read-only check (nothing is changed) =="
Invoke-SqlText $ShowSql @('-A', '-F', ' | ')
if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
Write-Host (Get-SqlValue $LeftBehindSql)
$V = Get-SqlValue $VerdictSql
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host '2026-12-13c is ALREADY applied. Nothing to do.' }
elseif ($V -eq 'ready')   { Write-Host 'READY to apply: deleting a task will also remove its fact and document links.' }
else                      { Write-Host 'NOT SAFE TO APPLY (the procedure is missing or its body is not the 2026-09-30 one). Send this output to Claude.' }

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
Write-Host 'Applied 2026-12-13c: deleting a task now also removes its fact and document links. Everything else unchanged (fingerprint matched).'
Write-Host 'No build needed for this script.'
