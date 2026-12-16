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
#   6. the migrations applied on production 2026-12-16 13:52-14:25, in production's order (each one's own guard widened
#      to exactly <name>), then a check that the bodies equal production's fingerprints; PROD_STATE=1100 skips this step
#      and gives production as it was at 11:00 (before S2 Phase 1, F2, the cross-case hotfix, the section guard, XS-B1);
#      only while "etabella" itself predates production's 14:04 folder code (checked first; since 2026-12-16 ~14:45 it
#      carries production's folder triggers and Admin Move/Copy, so use the existing etabella_scratch_perm_v1 instead).
#      Step 6 also works when "etabella" already has them (every migration re-applies cleanly; proven 2026-12-16);
#   7. PROD_STATE=1511 (default) also applies the S2 folder-hides LISTING script exactly as production ran it at
#      2026-12-16 15:11:28 IST (et_bundles, elastic.et_bundles, et_bundle_search, et_bundledetail leave out hidden folders,
#      other members' private sections and documents whose own folder is hidden). The script lives on the S2 branch
#      (fix/s2-search-folder-hides, commit 92cfdaebf, not merged here yet): LISTING_SQL=<path> names a copy; the script
#      itself must have md5 76f7afa3 (LF, as applied), so only production's exact script is accepted;
#   8. PROD_STATE=1526 (default) also applies the S2 DOC-OPEN script exactly as production ran it at 2026-12-16
#      15:26:10 IST (new et_doc_visible and et_can_access_filedata gate; et_individual_doc_info leaves out documents the
#      caller may not see), with the script's own production checks switched on (etabella.s2_prod_guard=on). Also on
#      fix/s2-search-folder-hides (bfca0acea), not merged here: DOC_OPEN_SQL=<path> names a copy; md5 97bc9a9c (LF) only;
#   9. a read-only parity report (check-prod-parity.sql).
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

PROD_STATE="${PROD_STATE:-1526}"
[[ "$PROD_STATE" == "1526" || "$PROD_STATE" == "1511" || "$PROD_STATE" == "1425" || "$PROD_STATE" == "1100" ]] \
  || die "PROD_STATE must be 1526 (default), 1511, 1425 or 1100; got '$PROD_STATE'"
if [[ "$PROD_STATE" == "1511" || "$PROD_STATE" == "1526" ]]; then
  LISTING_SQL="${LISTING_SQL:-$BE_ROOT/migrations/dev_etabella_tech_uuid_2026-12-16_folder_hides_listing.sql}"
  [[ -f "$LISTING_SQL" ]] || die "PROD_STATE=1511 needs the S2 listing script (missing: $LISTING_SQL). It is on fix/s2-search-folder-hides (92cfdaebf), not merged here yet: pass LISTING_SQL=<a copy of it>, or PROD_STATE=1425. Nothing was changed"
  lmd5="$(tr -d '\r' < "$LISTING_SQL" | md5sum | cut -c1-32)"
  [[ "$lmd5" == "76f7afa34b45caba3a5ab8a6a985d3e1" ]] \
    || die "LISTING_SQL is not the script production ran at 15:11 (md5 $lmd5, want 76f7afa34b45caba3a5ab8a6a985d3e1). Nothing was changed"
fi
if [[ "$PROD_STATE" == "1526" ]]; then
  DOC_OPEN_SQL="${DOC_OPEN_SQL:-$BE_ROOT/migrations/dev_etabella_tech_uuid_2026-12-16_folder_hides_doc_open.sql}"
  [[ -f "$DOC_OPEN_SQL" ]] || die "PROD_STATE=1526 needs the S2 doc-open script (missing: $DOC_OPEN_SQL). It is on fix/s2-search-folder-hides (bfca0acea), not merged here yet: pass DOC_OPEN_SQL=<a copy of it>, or PROD_STATE=1511. Nothing was changed"
  dmd5="$(tr -d '\r' < "$DOC_OPEN_SQL" | md5sum | cut -c1-32)"
  [[ "$dmd5" == "97bc9a9cb3c9bf971572d0ef33aeaf23" ]] \
    || die "DOC_OPEN_SQL is not the script production ran at 15:26 (md5 $dmd5, want 97bc9a9cb3c9bf971572d0ef33aeaf23 from bfca0acea; the earlier versions were refused on production). Nothing was changed"
fi
if [[ "$PROD_STATE" == "1100" ]]; then
  # production at 11:00 is only reproducible while the isolated copy itself predates production's 14:04 folder code:
  # since 2026-12-16 "etabella" may carry the section guard and production's Admin Move/Copy, which the schema dump
  # would bring in. Checked (read only) before anything is created.
  old="$(docker exec "$PG" psql -U postgres -X -At -d etabella -c "
    SELECT (SELECT count(*) FROM pg_trigger WHERE tgname LIKE 'trg_bundle%section_guard' AND NOT tgisinternal) || ' '
        || (SELECT left(md5(replace(pg_get_functiondef(p.oid), E'\\r', '')), 8) FROM pg_proc p
             WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_admin_move_bundles') || ' '
        || (SELECT left(md5(replace(pg_get_functiondef(p.oid), E'\\r', '')), 8) FROM pg_proc p
             WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_admin_copy_bundles')")"
  [[ "$old" == "0 8cac5fc4 92a57f00" ]] \
    || die "PROD_STATE=1100 cannot be built from today's isolated copy (guard triggers / move / copy: $old, want 0 8cac5fc4 92a57f00): it already carries production's 14:04+ folder code. Nothing was changed; for the 11:00 state use the existing etabella_scratch_perm_v1"
fi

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

# 6. production 2026-12-16 13:52-14:25 (default PROD_STATE=1425; PROD_STATE=1100 = production before these)
case "$PROD_STATE" in
  1100)
    echo "== PROD_STATE=1100: production as of 2026-12-16 11:00 (the 13:52-14:25 migrations are NOT applied)" ;;
  1425|1511|1526)
    for step in \
      "13:52:40 dev_etabella_tech_uuid_2026-12-16_search_folder_hides.sql" \
      "14:02:35 dev_etabella_tech_uuid_2026-12-16_xsec_section_guard_index.sql" \
      "14:04:54 dev_etabella_tech_uuid_2026-12-16_xsec_f2_own_section.sql" \
      "14:07:55 dev_etabella_tech_uuid_2026-12-16_bundledetail_cross_case_hotfix.sql" \
      "14:08:09 dev_etabella_tech_uuid_2026-12-16_xsec_section_guard.sql" \
      "14:25:28 dev_etabella_tech_uuid_2026-12-16_xsec_xsb1_admin_move_tree.sql"; do
      file="$BE_ROOT/migrations/${step#* }"
      [[ -f "$file" ]] || die "missing $file (this branch needs fix/rt-qa-2026-10-28 at 22bac39e1 or later)"
      echo "== production ${step%% *}: ${step#* }"
      # each migration admits etabella_tech_uuid and its own etabella_scratch_<x>* copies; admit exactly <name> instead
      sed -E "s/current_database\(\) NOT LIKE 'etabella\\\\_scratch\\\\_[a-z0-9]+%'/current_database() <> '$NAME'/" "$file" \
        | psql_q -d "$NAME"
    done
    # the bodies must now be production's (CR-less md5 of pg_get_functiondef, read on production after 14:25)
    got="$(docker exec "$PG" psql -U postgres -X -At -d "$NAME" -c "
      SELECT string_agg(p.proname || '=' || left(md5(replace(pg_get_functiondef(p.oid), E'\\r', '')), 8), ' ' ORDER BY p.proname)
        FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN
          ('et_admin_copy_bundles', 'et_admin_move_bundles', 'et_bundledetail', 'et_bundledetail_search',
           'fn_bundledetail_section_guard', 'fn_bundlemaster_section_guard')")"
    want="et_admin_copy_bundles=940f5125 et_admin_move_bundles=0d65f1d7 et_bundledetail=087cc9f0 et_bundledetail_search=a10cb75b fn_bundledetail_section_guard=3ee5802f fn_bundlemaster_section_guard=3c64a931"
    [[ "$got" == "$want" ]] || die "bodies differ from production 14:25: got [$got], want [$want]"
    echo "== bodies = production 2026-12-16 14:25 ($want)"
    if [[ "$PROD_STATE" != "1425" ]]; then
      echo "== production 15:11:28: S2 folder-hides listing ($LISTING_SQL)"
      # the script admits etabella_tech_uuid, etabella_rg, etabella and etabella_scratch_s2*; admit exactly <name> instead
      tr -d '\r' < "$LISTING_SQL" \
        | sed -E "s/current_database\(\) NOT IN \('etabella_tech_uuid', 'etabella_rg', 'etabella'\) AND current_database\(\) NOT LIKE 'etabella\\\\_scratch\\\\_s2%'/current_database() <> '$NAME'/" \
        | psql_q -d "$NAME"
      got="$(docker exec "$PG" psql -U postgres -X -At -d "$NAME" -c "
        SELECT string_agg(n.nspname || '.' || p.proname || '=' || left(md5(replace(pg_get_functiondef(p.oid), E'\\r', '')), 8), ' ' ORDER BY n.nspname, p.proname)
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE (n.nspname = 'public' AND p.proname IN ('et_bundles', 'et_bundle_search', 'et_bundledetail'))
            OR (n.nspname = 'elastic' AND p.proname = 'et_bundles')")"
      want="elastic.et_bundles=4e9ac798 public.et_bundle_search=b2909acc public.et_bundledetail=45cba4fc public.et_bundles=ba03f025"
      [[ "$got" == "$want" ]] || die "listing bodies differ from production 15:11: got [$got], want [$want]"
      echo "== bodies = production 2026-12-16 15:11 ($want)"
    fi
    if [[ "$PROD_STATE" == "1526" ]]; then
      echo "== production 15:26:10: S2 folder-hides doc open ($DOC_OPEN_SQL), with its production checks on"
      # same guard shape as the listing script; etabella.s2_prod_guard=on runs its production before-body checks here too
      tr -d '\r' < "$DOC_OPEN_SQL" \
        | sed -E "s/current_database\(\) NOT IN \('etabella_tech_uuid', 'etabella_rg', 'etabella'\) AND current_database\(\) NOT LIKE 'etabella\\\\_scratch\\\\_s2%'/current_database() <> '$NAME'/" \
        | docker exec -i -e PGOPTIONS='-c etabella.s2_prod_guard=on' "$PG" psql -U postgres -v ON_ERROR_STOP=1 -X -q -d "$NAME"
      got="$(docker exec "$PG" psql -U postgres -X -At -d "$NAME" -c "
        SELECT string_agg(p.proname || '=' || left(md5(replace(pg_get_functiondef(p.oid), E'\\r', '')), 8), ' ' ORDER BY p.proname)
          FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
           AND p.proname IN ('et_can_access_filedata', 'et_doc_visible', 'et_individual_doc_info')")"
      want="et_can_access_filedata=30c406e9 et_doc_visible=c62e2080 et_individual_doc_info=587c6ff8"
      [[ "$got" == "$want" ]] || die "doc-open bodies differ from production 15:26: got [$got], want [$want]"
      echo "== bodies = production 2026-12-16 15:26 ($want)"
    fi
    ;;
esac

echo "== parity report (read only)"
docker exec -i "$PG" psql -U postgres -X -d "$NAME" -P pager=off < "$HERE/check-prod-parity.sql"
echo "== $NAME ready"
