# Task participants in the Documents card (owner 2026-12-13): check and apply to etabella_tech_uuid (eTabella 3.0 database)
#   2026-12-13i_task_participants_in_documents.up.sql
#
#   1. Check only (changes nothing; read-only session): prints the six participant rows as they are and the verdict.
#        powershell -ExecutionPolicy Bypass -File .\apply-task-participants-in-documents-2026-12-13i.ps1
#   2. Apply (check again, apply in one transaction, check after):
#        powershell -ExecutionPolicy Bypass -File .\apply-task-participants-in-documents-2026-12-13i.ps1 -Apply
#
# What the script does: the six participant permissions (View / Add / Edit / Delete participant, Create role or
# organisation, Export participants) show on the role pages under Documents > Task participants instead of Presentation >
# Participants: "cShowHeading" and "cShowGroup" of those six "PermissionCatalogue" rows change, nothing else ("nShowOrder"
# 150-155 stays, so the group is the last of Documents). No role value, case value, person or team change, other row,
# function, column, index or trigger changes; the kit proves it with a fingerprint before and after (the two changed
# values left out). The rollback is 2026-12-13i_task_participants_in_documents.down.sql (puts Presentation > Participants
# back; it overwrites the same two values, so it runs only with the owner's yes).
# The kit refuses another database and any state but the expected one; a refusal changes nothing. A script that fails
# is rolled back by itself. Run again once applied: writes nothing.
# Verdicts: ready, applied, refuse.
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
$UpFile = '2026-12-13i_task_participants_in_documents.up.sql'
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
    $tmp = Join-Path $env:TEMP ('tpd-' + [guid]::NewGuid().ToString('N') + '.sql')
    [System.IO.File]::WriteAllText($tmp, $Sql, (New-Object System.Text.UTF8Encoding $false))
    try { & $Psql @Common @Extra -f $tmp } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Get-SqlValue([string]$Sql) {
    $out = @(Invoke-SqlText $Sql @('-At'))
    if ($LASTEXITCODE -ne 0) { Stop-Kit "Query failed. Nothing was changed by this query." }
    return "$($out[0])".Trim()
}

$Six = "ARRAY['people.view_participants', 'people.add_participant', 'people.edit_participant', 'people.delete_participant', 'people.create_role_or_organisation', 'people.export_participants']"

# Prerequisites first: a query naming the display columns runs only when they exist.
$PrereqSql = @'
SELECT CASE WHEN to_regclass('public."PermissionCatalogue"') IS NULL THEN 'refuse'
            WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue'
                   AND column_name IN ('cShowHeading', 'cShowGroup', 'nShowOrder')) <> 3 THEN 'refuse'
            ELSE 'ok' END;
'@
# The up script's own guard list, as one word.
$StateSql = @"
SELECT CASE
  WHEN n <> 6 THEN 'refuse'
  WHEN n_new = 6 AND other_tp = 0 THEN 'applied'
  WHEN n_old = 6 AND other_tp = 0 AND other_pp = 0 AND docs_n > 0 AND docs_max < six_min THEN 'ready'
  ELSE 'refuse' END
FROM (SELECT count(*) FILTER (WHERE c."cKey" = ANY ($Six)) AS n,
             count(*) FILTER (WHERE c."cKey" = ANY ($Six) AND c."cShowHeading" = 'Presentation' AND c."cShowGroup" = 'Participants') AS n_old,
             count(*) FILTER (WHERE c."cKey" = ANY ($Six) AND c."cShowHeading" = 'Documents' AND c."cShowGroup" = 'Task participants') AS n_new,
             count(*) FILTER (WHERE NOT c."cKey" = ANY ($Six) AND c."cShowGroup" = 'Task participants') AS other_tp,
             count(*) FILTER (WHERE NOT c."cKey" = ANY ($Six) AND c."cShowHeading" = 'Presentation' AND c."cShowGroup" = 'Participants') AS other_pp,
             count(*) FILTER (WHERE NOT c."cKey" = ANY ($Six) AND c."cShowHeading" = 'Documents') AS docs_n,
             max(c."nShowOrder") FILTER (WHERE NOT c."cKey" = ANY ($Six) AND c."cShowHeading" = 'Documents') AS docs_max,
             min(c."nShowOrder") FILTER (WHERE c."cKey" = ANY ($Six)) AS six_min
        FROM public."PermissionCatalogue" c) s;
"@
function Get-Verdict {
    $p = Get-SqlValue $PrereqSql
    if ($p -ne 'ok') { return $p }
    return (Get-SqlValue $StateSql)
}

$ReportSql = @"
\echo '1. The six participant permissions as they are'
SELECT c."cKey" AS key, c."cLabel" AS label, c."cShowHeading" AS card, c."cShowGroup" AS "group", c."nShowOrder" AS show_order,
       c."bShowGlobal" AS global_pages, c."bShowCase" AS case_pages
  FROM public."PermissionCatalogue" c WHERE c."cKey" = ANY ($Six) ORDER BY c."nShowOrder";
\echo '2. The Documents and Presentation cards without them'
SELECT c."cShowHeading" AS card, count(*) AS rows, min(c."nShowOrder") AS first_order, max(c."nShowOrder") AS last_order,
       string_agg(DISTINCT c."cShowGroup", ', ') AS groups
  FROM public."PermissionCatalogue" c
 WHERE c."cShowHeading" IN ('Documents', 'Presentation') AND NOT c."cKey" = ANY ($Six) GROUP BY 1 ORDER BY 1;
\echo '3. Other rows already in a Task participants group or in Presentation > Participants (expected: none)'
SELECT c."cKey" AS key, c."cShowHeading" AS card, c."cShowGroup" AS "group" FROM public."PermissionCatalogue" c
 WHERE NOT c."cKey" = ANY ($Six) AND (c."cShowGroup" = 'Task participants' OR (c."cShowHeading" = 'Presentation' AND c."cShowGroup" = 'Participants'));
"@

# What must not move: the catalogue (the two changed values of the six left out), every role value table, roles, and
# every function body, column, index and trigger of the public schema. A table this database does not have counts as
# 'none' (scratch databases).
function Get-TablePart([string]$Tag, [string]$Table) {
    return "  UNION ALL SELECT '$Tag ' || CASE WHEN to_regclass('public.""$Table""') IS NULL THEN 'none' ELSE " +
           "COALESCE((xpath('/row/h/text()', query_to_xml('SELECT md5(string_agg(to_jsonb(t)::text, ''|'' ORDER BY to_jsonb(t)::text)) AS h FROM public.""$Table"" t', false, true, '')))[1]::text, 'empty') END`n"
}
$FingerprintSql = "SELECT md5(string_agg(x, '|' ORDER BY x)) FROM (`n" +
    "  SELECT 'pc ' || md5(string_agg(CASE WHEN c.""cKey"" = ANY ($Six) THEN (to_jsonb(c) - 'cShowHeading' - 'cShowGroup')::text ELSE to_jsonb(c)::text END, '|' ORDER BY c.""cKey"")) AS x FROM public.""PermissionCatalogue"" c`n" +
    (Get-TablePart 'g' 'RoleCatalogueGrant') + (Get-TablePart 'k' 'CaseRoleCatalogueGrant') +
    (Get-TablePart 'p' 'UserCatalogueOverride') + (Get-TablePart 't' 'TeamCatalogueOverride') +
    (Get-TablePart 'm' 'RoleMaster') + (Get-TablePart 'l' 'RoleGrantSeedLog') + @'
  UNION ALL
  SELECT 'f ' || p.oid::regprocedure::text || ' ' || md5(p.prosrc)
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public'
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
$V = Get-Verdict
if ($V -ne 'refuse' -or (Get-SqlValue $PrereqSql) -eq 'ok') {
    Invoke-SqlText $ReportSql @('-A', '-F', ' | ')
    if ($LASTEXITCODE -ne 0) { Stop-Kit 'The read-only check failed. Nothing was changed.' }
}
Write-Host "`nVerdict: $V"
if     ($V -eq 'applied') { Write-Host '2026-12-13i is ALREADY applied. Nothing to do.' }
elseif ($V -eq 'ready')   { Write-Host 'READY to apply: the 6 participant permissions would show under Documents > Task participants (same order, same values).' }
else                      { Write-Host 'NOT SAFE TO APPLY (the six rows or the cards around them are not as expected). Send this output to Claude.' }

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
if ((Get-Verdict) -ne 'applied') { Stop-Kit 'After-check failed: the six rows are not under Documents > Task participants. Send this output to Claude.' }
$After = Get-SqlValue $FingerprintSql
if ($After -ne $Before) { Stop-Kit 'After-check failed: a catalogue value, role value, case value, person or team change, role, function, column, index or trigger moved. Send this output to Claude.' }

# ---- 3. After (read-only) -----------------------------------------------------------------------------------------------
Write-Host "`n== After =="
Invoke-SqlText $ReportSql @('-A', '-F', ' | ')
Clear-Secrets
Write-Host 'Applied 2026-12-13i: the 6 participant permissions show under Documents > Task participants. Everything else unchanged (fingerprint matched).'
Write-Host 'No build needed: the role pages read the display columns on their next load.'
