#!/bin/sh
# Run dev_etabella_tech_uuid_2026-12-16e_ocr_screens_test.sql in the isolated stack's throwaway database etabella_rg,
# inside ONE transaction that is rolled back: nothing is left behind and nothing has to be deleted.
#   sh migrations/ocr3e-sqltest.sh          RED (without the 16e migration)
#   sh migrations/ocr3e-sqltest.sh after    GREEN (with it)
set -e
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")"
strip() { sed -e '/^BEGIN;$/d' -e '/^COMMIT;$/d' "$1"; }
D=.ocr3e-sqltest.tmp; mkdir -p "$D"
strip dev_etabella_tech_uuid_2026-12-15_process_runs.sql > "$D/base.sql"
strip dev_etabella_tech_uuid_2026-12-16d_ocr_worker.sql > "$D/ocr.sql"
strip dev_etabella_tech_uuid_2026-12-16e_ocr_screens.sql > "$D/after.sql" 2>/dev/null || true
cp dev_etabella_tech_uuid_2026-12-16e_ocr_screens_test.sql "$D/test.sql"
printf 'BEGIN;\n\\i /tmp/ocr3e/test.sql\nROLLBACK;\n' > "$D/wrap.sql"
docker exec iso-postgres sh -c 'rm -rf /tmp/ocr3e && mkdir -p /tmp/ocr3e'
for f in base ocr after test wrap; do docker cp "$D/$f.sql" iso-postgres:/tmp/ocr3e/$f.sql; done
rm -rf "$D"
if [ "$1" = after ]; then AFTER="-v after=/tmp/ocr3e/after.sql"; else AFTER=""; fi
docker exec iso-postgres psql -U postgres -d etabella_rg -v ON_ERROR_STOP=1 -v base=/tmp/ocr3e/base.sql \
  -v ocr=/tmp/ocr3e/ocr.sql $AFTER -f /tmp/ocr3e/wrap.sql
