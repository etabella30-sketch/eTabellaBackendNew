#!/usr/bin/env bash
# Two-session test of dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql. THROWAWAY LOCAL SERVER ONLY.
#   PSQL=<path to psql> PGHOST=127.0.0.1 PGPORT=<port> PGUSER=<user> \
#     bash ..._test_concurrency.sh <path>/dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql
# It (re)creates the database etabella_rg on that local server for each scenario, and refuses any other host.
#
# Session A numbers tabs below b0 (section 1) and keeps its transaction open for 4 s. Session B starts at once, waits
# 1.5 s, sets lock_timeout = 1 s and tries something. Expected:
#   V1  B numbers tabs in section 2 of the same case       -> waits for A (one run per case at a time): lock timeout
#   V2  B renames a file below b0 that A does not change    -> waits for A (A holds everything below b0): lock timeout
#   V2  B renames a folder below b0 that A does not change  -> lock timeout
#   ok  B renames a file in section 2 (not below b0)        -> done at once (A does not lock more than it needs)
set -u
MIG="${1:?give the migration file}"
PSQL="${PSQL:-psql}"
case "${PGHOST:-}" in 127.0.0.1|localhost|::1) ;; *) echo "REFUSED: PGHOST must be a local throwaway server"; exit 2;; esac
export PGCLIENTENCODING=UTF8
HERE="$(cd "$(dirname "$0")" && pwd)"
FIXTURE="$HERE/dev_etabella_tech_uuid_2026-12-14_folder_order_autotab_test_concurrency.sql"
FAILED=0

scenario() {   # $1 name, $2 session B statement, $3 expected: timeout | ok
  "$PSQL" -X -q -d postgres -c "DROP DATABASE IF EXISTS etabella_rg" -c "CREATE DATABASE etabella_rg" || exit 1
  "$PSQL" -X -q -d etabella_rg -v ON_ERROR_STOP=1 -v after="$MIG" -f "$FIXTURE" || exit 1
  local outA outB
  outA="$(mktemp)"; outB="$(mktemp)"
  "$PSQL" -X -q -At -d etabella_rg -v ON_ERROR_STOP=1 -c "BEGIN" -c "SELECT t_apply(u('51'), u('b0'))" \
    -c "SELECT pg_sleep(4)" -c "COMMIT" >"$outA" 2>&1 &
  local pidA=$!
  "$PSQL" -X -q -At -d etabella_rg -v ON_ERROR_STOP=1 -c "SELECT pg_sleep(1.5)" -c "SET lock_timeout = '1s'" \
    -c "$2" >"$outB" 2>&1
  wait "$pidA"
  local got=ok
  grep -q "lock timeout" "$outB" && got=timeout
  if ! grep -q "^Saved$" "$outA"; then
    echo "FAIL $1: session A did not save: $(tr '\n' ' ' <"$outA")"; FAILED=1
  elif [ "$got" = "$3" ]; then
    echo "PASS $1 ($got)"
  else
    echo "FAIL $1: expected $3, got $got: $(tr '\n' ' ' <"$outB")"; FAILED=1
  fi
  rm -f "$outA" "$outB"
}

scenario "V1 another section of the same case waits" "SELECT t_apply(u('52'), u('90'))" timeout
scenario "V2 unchanged file below the folder is held" "UPDATE \"BundleDetail\" SET \"cFilename\" = 'renamed.pdf' WHERE \"nBundledetailid\" = u('fb')" timeout
scenario "V2 unchanged folder below the folder is held" "UPDATE \"BundleMaster\" SET \"cBundlename\" = 'Renamed' WHERE \"nBundleid\" = u('b2')" timeout
scenario "control: a file outside is not held" "UPDATE \"BundleDetail\" SET \"cFilename\" = 'renamed.pdf' WHERE \"nBundledetailid\" = u('f9')" ok

if [ "$FAILED" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; exit 1; fi
