#!/bin/sh
# Run dev_etabella_tech_uuid_2026-12-16h_doc_delete_test.sql in the isolated stack's throwaway database etabella_rg,
# in its own schema, inside ONE transaction that is rolled back: nothing is left behind and nothing has to be deleted.
#   sh migrations/docdel-sqltest.sh
set -e
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")"
D=.docdel-sqltest.tmp; mkdir -p "$D"
# the scripts' own BEGIN/COMMIT are dropped (the wrapper holds the one transaction) and public. is dropped so that
# everything lands in the test schema
for p in fn:dev_etabella_tech_uuid_2026-12-16h_doc_delete.sql rollback:dev_etabella_tech_uuid_2026-12-16h_doc_delete_rollback.sql; do
  n=${p%%:*}; f=${p#*:}
  if [ -f "$f" ]; then tr -d '\r' < "$f" | sed -e '/^BEGIN;$/d' -e '/^COMMIT;$/d' -e 's/public\.//g' > "$D/$n.sql"; else echo "-- $f missing" > "$D/$n.sql"; fi
done
tr -d '\r' < dev_etabella_tech_uuid_2026-12-16h_doc_delete_test.sql > "$D/test.sql"
printf 'BEGIN;\nCREATE SCHEMA t_docdel;\nSET LOCAL search_path = t_docdel;\n\\i /tmp/docdel/test.sql\nROLLBACK;\n' > "$D/wrap.sql"
docker exec iso-postgres sh -c 'rm -rf /tmp/docdel && mkdir -p /tmp/docdel'
for f in fn rollback test wrap; do docker cp "$D/$f.sql" iso-postgres:/tmp/docdel/$f.sql; done
rm -rf "$D"
docker exec iso-postgres psql -U postgres -d etabella_rg -v ON_ERROR_STOP=1 -v fn=/tmp/docdel/fn.sql \
  -v rollback=/tmp/docdel/rollback.sql -f /tmp/docdel/wrap.sql
