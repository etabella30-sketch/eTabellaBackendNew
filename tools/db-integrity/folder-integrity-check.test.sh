#!/usr/bin/env bash
# Test of the READ-ONLY folder integrity check (2026-12-16), on a NEW scratch database of the isolated stack:
#
#   bash docker/isolated/db/make-scratch-db.sh etabella_scratch_integrity_v1
#   bash tools/db-integrity/folder-integrity-check.test.sh etabella_scratch_integrity_v1
#
#  1. the runner refuses: a production database name, SQL that does not open a READ ONLY transaction, SQL with a write;
#  2. on the empty database every check reports 0 and the runner exits 0;
#  3. after test/defects-fixture.sql (one of each defect) every check reports exactly its defect and the runner exits 1;
#  4. the check wrote nothing: row counts of the folder tables are the same before and after it.
# The only writes are the fixture's, into the scratch database named here.
set -uo pipefail
DB="${1:?usage: folder-integrity-check.test.sh <etabella_scratch_integrity_* database>}"
[[ "$DB" =~ ^etabella_scratch_integrity[a-z0-9_]*$ ]] || { echo "REFUSED: etabella_scratch_integrity* databases only" >&2; exit 2; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN="$HERE/run-folder-integrity-check.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; fails=$((fails + 1)); }

# run the check; sets OUT and CODE
check() { OUT="$(bash "$RUN" "$@" 2>&1)"; CODE=$?; }
result() { printf '%s\n' "$OUT" | tr -d '\r' | awk -F'|' -v k="$1" '$1 == "RESULT" && $2 == k { print $3 }'; }
expect_results() { # label, then check=count pairs
  local label="$1"; shift
  local pair key want got
  for pair in "$@"; do
    key="${pair%%=*}"; want="${pair#*=}"; got="$(result "$key")"
    if [[ "$got" == "$want" ]]; then pass "$label: $key = $want"; else fail "$label: $key expected $want, got '${got}'"; fi
  done
}
counts() {
  docker exec iso-postgres psql -U postgres -X -At -d "$DB" -c \
    'SELECT (SELECT count(*) FROM "BundleMaster") || '"'"'/'"'"' || (SELECT count(*) FROM "BundleDetail") || '"'"'/'"'"' || (SELECT count(*) FROM "BMPermission")'
}

[[ -f "$RUN" && -f "$HERE/folder-integrity-check.sql" ]] || { fail "runner or check SQL missing"; echo "== $fails failed"; exit 1; }

# 1. refusals
check etabella_tech_uuid
[[ $CODE -eq 2 && "$OUT" == *REFUSED* ]] && pass "refuses the production database name" || fail "production name not refused (exit $CODE)"
check etabella.com.uuid
[[ $CODE -eq 2 && "$OUT" == *REFUSED* ]] && pass "refuses the DigitalOcean database name" || fail "DigitalOcean name not refused (exit $CODE)"
printf 'BEGIN;\nSELECT 1;\nROLLBACK;\n' > "$TMP/not-ro.sql"
check "$DB" "$TMP/not-ro.sql"
[[ $CODE -eq 2 && "$OUT" == *"READ ONLY"* ]] && pass "refuses SQL without BEGIN TRANSACTION READ ONLY" || fail "non-read-only SQL not refused (exit $CODE)"
printf 'BEGIN TRANSACTION READ ONLY;\nDELETE FROM "BundleMaster";\nROLLBACK;\n' > "$TMP/write.sql"
check "$DB" "$TMP/write.sql"
[[ $CODE -eq 2 && "$OUT" == *write* ]] && pass "refuses SQL with a write statement" || fail "SQL with a write not refused (exit $CODE)"

ALL=(parent_loops orphan_folders folder_parent_in_other_section document_folder_in_other_section document_folder_missing
     unhidden_below_hidden stored_counts_differ)

# 2. empty database: nothing to report
check "$DB"
expect_results "empty" "${ALL[@]/%/=0}"
[[ $CODE -eq 0 ]] && pass "empty: exit 0" || fail "empty: exit $CODE (expected 0)"

# 3. one of each defect
docker exec -i iso-postgres psql -U postgres -X -q -v ON_ERROR_STOP=1 -d "$DB" < "$HERE/test/defects-fixture.sql" >/dev/null \
  || { fail "defect fixture did not load"; echo "== $fails failed"; exit 1; }
before="$(counts)"
check "$DB"
expect_results "defects" parent_loops=1 orphan_folders=1 folder_parent_in_other_section=1 document_folder_in_other_section=1 \
  document_folder_missing=1 unhidden_below_hidden=2 stored_counts_differ=2
[[ $CODE -eq 1 ]] && pass "defects: exit 1" || fail "defects: exit $CODE (expected 1)"
for name in 'PI Loop One' 'PI Orphan' 'PI Private Under Shared' 'PIX-2' 'PIX-3' 'PI Alpha Two' 'PI Wrong Counts'; do
  [[ "$OUT" == *"$name"* ]] && pass "defects: sample names $name" || fail "defects: sample does not name $name"
done
[[ "$OUT" == *"PI Loop One"*"PI Loop Two"* || "$OUT" == *"PI Loop Two"*"PI Loop One"* ]] && pass "defects: loop chain shows both folders" \
  || fail "defects: loop chain incomplete"

# 4. the check changed nothing
after="$(counts)"
[[ "$before" == "$after" ]] && pass "read only: folder/document/hide row counts unchanged ($after)" || fail "row counts changed: $before -> $after"

echo "== $fails failed"
[[ $fails -eq 0 ]]
