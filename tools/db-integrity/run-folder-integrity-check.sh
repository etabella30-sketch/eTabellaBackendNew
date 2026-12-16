#!/usr/bin/env bash
# READ-ONLY folder integrity check on the ISOLATED test stack (2026-12-16).
#
#   bash tools/db-integrity/run-folder-integrity-check.sh <database> [check.sql]
#
# <database>: "etabella" (the isolated copy) or a scratch database etabella_scratch_* / perm_* in container iso-postgres.
# Production (etabella_tech_uuid on Vultr) is refused here: run-folder-integrity-check-prod.ps1, only with the owner's yes.
# The DigitalOcean database (etabella.com.uuid) is never a target.
#
# Read-only three times over:
#  - the SQL file must open with BEGIN TRANSACTION READ ONLY; and end with ROLLBACK;, and may contain no write
#    statement (INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, ...): otherwise nothing runs;
#  - the session runs with default_transaction_read_only=on;
#  - the SQL itself stops unless its transaction is read only.
# Output: one "RESULT|<check>|<count>" line per check, then up to 50 sample rows. Exit 0 = nothing found,
# 1 = problems found, 2 = refused or failed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DB="${1:-}"
SQL="${2:-$HERE/folder-integrity-check.sql}"
refuse() { echo "REFUSED: $*. Nothing was run." >&2; exit 2; }

[[ -n "$DB" ]] || refuse "usage: run-folder-integrity-check.sh <database> [check.sql]"
case "$DB" in
  etabella_tech_uuid) refuse "$DB is production: use run-folder-integrity-check-prod.ps1, and only with the owner's yes" ;;
  etabella.com.uuid|dev.etabella.com.uuid|*etabella.com*) refuse "$DB is the legacy DigitalOcean database: never a target" ;;
esac
[[ "$DB" == "etabella" || "$DB" =~ ^(etabella_scratch_[a-z0-9_]+|perm_[a-z0-9_]+)$ ]] \
  || refuse "\"$DB\" is not an isolated-stack database (etabella, etabella_scratch_*, perm_*)"
[[ -f "$SQL" ]] || refuse "no SQL file $SQL"

# the SQL: comments and psql meta-commands set aside, the first statement must be BEGIN TRANSACTION READ ONLY; and the
# last ROLLBACK;, with no write in between
body="$(tr -d '\r' < "$SQL" | sed -e 's/--.*$//' | grep -v '^[[:space:]]*\\' | grep -v '^[[:space:]]*$')"
first="$(printf '%s\n' "$body" | head -1)"
last="$(printf '%s\n' "$body" | tail -1)"
[[ "$first" =~ ^[[:space:]]*BEGIN[[:space:]]+TRANSACTION[[:space:]]+READ[[:space:]]+ONLY[[:space:]]*\;[[:space:]]*$ ]] \
  || refuse "$SQL does not open with BEGIN TRANSACTION READ ONLY;"
[[ "$last" =~ ^[[:space:]]*ROLLBACK[[:space:]]*\;[[:space:]]*$ ]] || refuse "$SQL does not end with ROLLBACK;"
if printf '%s\n' "$body" | grep -qiE '\b(INSERT|UPDATE|DELETE|MERGE|TRUNCATE|CREATE|ALTER|DROP|GRANT|REVOKE|COPY|VACUUM|REINDEX|CLUSTER|COMMIT|CALL|LOCK|REFRESH|IMPORT|LISTEN|NOTIFY|PREPARE)\b'; then
  refuse "$SQL contains a write statement (or another statement a read-only check never needs)"
fi

# the server: the isolated stack's iso-postgres, on its internal network only
project="$(docker inspect iso-postgres -f '{{index .Config.Labels "com.docker.compose.project"}}' 2>/dev/null)" \
  || refuse "container iso-postgres is not running"
[[ "$project" == "etabella-isolated" ]] || refuse "iso-postgres belongs to Docker project \"$project\", not etabella-isolated"
[[ "$(docker network inspect etabella-isolated_closed -f '{{.Internal}}')" == "true" ]] || refuse "etabella-isolated_closed is not internal"
nets="$(docker inspect iso-postgres -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}')"
[[ "${nets% }" == "etabella-isolated_closed" ]] || refuse "iso-postgres is on \"${nets% }\", not only on etabella-isolated_closed"

out="$(docker exec -i -e PGOPTIONS='-c default_transaction_read_only=on' iso-postgres \
         psql -U postgres -X -q -v ON_ERROR_STOP=1 -d "$DB" < "$SQL" 2>&1)"
code=$?
printf '%s\n' "$out"
[[ $code -eq 0 ]] || { echo "FAILED: psql stopped with exit code $code" >&2; exit 2; }
printf '%s\n' "$out" | tr -d '\r' | grep -q '^RESULT|' || { echo "FAILED: no RESULT lines" >&2; exit 2; }
if printf '%s\n' "$out" | tr -d '\r' | awk -F'|' '$1 == "RESULT" && $3 ~ /^[0-9]+$/ && $3 > 0 { found = 1 } END { exit found ? 0 : 1 }'; then
  exit 1
fi
exit 0
