#!/usr/bin/env bash
# =====================================================================================================================
# ISOLATED TEST STACK — make a production-parity scratch database on iso-postgres (2026-12-16).
#
#   bash docker/isolated/db/make-scratch-db.sh <name>        # name: perm_* or etabella_scratch_*
#
# Makes a NEW, EMPTY database <name> on the isolated stack's Postgres (container iso-postgres, Docker project
# etabella-isolated, internal network) and gives it:
#   1. the schema of the isolated copy "etabella" (pg_dump --schema-only: tables, functions, triggers; no rows);
#   2. the rows of the small lookup table "Codemaster" (section types etc.; no case, user or document data);
#   3. 10-sym-bundle-triggers.sql  production's folder trigger functions, triggers and derived columns;
#   4. 20-prod-parity-functions.sql production's bodies of the folder procedures that differ on the isolated copy;
#   5. the Case Home scoped-count functions as applied on production 2026-12-16 (S1 migration, guard widened to <name>);
#   6. a read-only parity report (check-prod-parity.sql).
# Then it is ready for a test fixture (the permission matrix loads its own: e2e-real/permission-matrix in the front end).
#
# Safety:
#   - only on iso-postgres, which must belong to Docker project etabella-isolated on an internal network;
#   - only database names perm_* / etabella_scratch_*; never etabella, etabella_tech_uuid or anything else;
#   - never drops or overwrites: if <name> exists it stops (use a new name, e.g. a higher version suffix);
#   - reads "etabella" only through pg_dump (schema + one lookup table).
# =====================================================================================================================
set -euo pipefail

NAME="${1:-}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BE_ROOT="$(cd "$HERE/../../.." && pwd)"
PG=iso-postgres

die() { echo "make-scratch-db: $*" >&2; exit 1; }

[[ "$NAME" =~ ^(perm_[a-z0-9_]+|etabella_scratch_[a-z0-9_]+)$ ]] || die "name must be perm_* or etabella_scratch_* (lower case, digits, _); got '$NAME'"

# the container must be the isolated stack's Postgres on its internal network
[[ "$(docker inspect "$PG" -f '{{index .Config.Labels "com.docker.compose.project"}}' 2>/dev/null)" == "etabella-isolated" ]] \
  || die "container $PG is not the isolated stack's (Docker project etabella-isolated)"
[[ "$(docker network inspect etabella-isolated_closed -f '{{.Internal}}' 2>/dev/null)" == "true" ]] \
  || die "network etabella-isolated_closed is not internal"
docker inspect "$PG" -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' | grep -qx 'etabella-isolated_closed ' \
  || die "$PG must be on etabella-isolated_closed only"

psql_q() { docker exec -i "$PG" psql -U postgres -v ON_ERROR_STOP=1 -X -q "$@"; }

exists="$(docker exec "$PG" psql -U postgres -X -Atc "select count(*) from pg_database where datname = '$NAME'")"
[[ "$exists" == "0" ]] || die "database $NAME already exists; nothing was changed (this script never drops or overwrites; pick a new name)"

echo "== creating $NAME"
docker exec "$PG" createdb -U postgres "$NAME"

echo "== schema of the isolated copy 'etabella' (no rows)"
docker exec "$PG" sh -c "pg_dump -U postgres --schema-only --no-owner --no-privileges etabella | psql -U postgres -X -q -d '$NAME' -v ON_ERROR_STOP=1" > /dev/null

echo "== lookup rows: Codemaster"
docker exec "$PG" sh -c "pg_dump -U postgres --data-only --table='public.\"Codemaster\"' etabella | psql -U postgres -X -q -d '$NAME' -v ON_ERROR_STOP=1" > /dev/null

echo "== 10-sym-bundle-triggers.sql"
psql_q -d "$NAME" < "$HERE/10-sym-bundle-triggers.sql"

echo "== 20-prod-parity-functions.sql"
psql_q -d "$NAME" < "$HERE/20-prod-parity-functions.sql"

echo "== Case Home scoped counts (S1, as applied on production 2026-12-16 11:00)"
S1="$BE_ROOT/migrations/dev_etabella_tech_uuid_2026-12-16_case_home_scoped_counts.sql"
[[ -f "$S1" ]] || die "missing $S1"
# the migration's own guard admits etabella_tech_uuid and etabella_scratch_s1*; admit exactly this new scratch database too
sed "s/current_database() <> 'etabella_tech_uuid' AND/current_database() NOT IN ('etabella_tech_uuid', '$NAME') AND/" "$S1" \
  | psql_q -d "$NAME"

echo "== parity report (read only)"
docker exec -i "$PG" psql -U postgres -X -d "$NAME" -P pager=off < "$HERE/check-prod-parity.sql"
echo "== $NAME ready"
