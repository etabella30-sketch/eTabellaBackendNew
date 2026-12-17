#!/bin/sh
# Run dev_etabella_tech_uuid_2026-12-16g_ocr_claim_restart_test.sql in the isolated stack's throwaway database
# etabella_rg, inside ONE transaction that is rolled back: nothing is left behind and nothing has to be deleted.
# The 16d test (with 16d) runs first, then 16g and its checks.
#   sh migrations/ocr3g-sqltest.sh          RED (without 16g)
#   sh migrations/ocr3g-sqltest.sh after    GREEN (with it)
set -e
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")"
strip() { sed -e '/^BEGIN;$/d' -e '/^COMMIT;$/d' "$1"; }
D=.ocr3g-sqltest.tmp; mkdir -p "$D"
strip dev_etabella_tech_uuid_2026-12-15_process_runs.sql > "$D/base.sql"
strip dev_etabella_tech_uuid_2026-12-16d_ocr_worker.sql > "$D/after.sql"
strip dev_etabella_tech_uuid_2026-12-16g_ocr_claim_restart.sql > "$D/g.sql" 2>/dev/null || true
strip dev_etabella_tech_uuid_2026-12-16g_ocr_claim_restart_rollback.sql > "$D/grb.sql" 2>/dev/null || true
cp dev_etabella_tech_uuid_2026-12-16d_ocr_worker_test.sql "$D/d16test.sql"
cp dev_etabella_tech_uuid_2026-12-16g_ocr_claim_restart_test.sql "$D/test.sql"
printf 'BEGIN;\n\\i /tmp/ocr3g/test.sql\nROLLBACK;\n' > "$D/wrap.sql"
docker exec iso-postgres sh -c 'rm -rf /tmp/ocr3g && mkdir -p /tmp/ocr3g'
for f in base after g grb d16test test wrap; do docker cp "$D/$f.sql" iso-postgres:/tmp/ocr3g/$f.sql; done
rm -rf "$D"
if [ "$1" = after ]; then G="-v g=/tmp/ocr3g/g.sql -v grb=/tmp/ocr3g/grb.sql"; else G=""; fi
docker exec iso-postgres psql -U postgres -d etabella_rg -v ON_ERROR_STOP=1 -v base=/tmp/ocr3g/base.sql \
  -v after=/tmp/ocr3g/after.sql -v d16test=/tmp/ocr3g/d16test.sql $G -f /tmp/ocr3g/wrap.sql
