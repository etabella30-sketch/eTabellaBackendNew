# Folder integrity check (read only)

`folder-integrity-check.sql` reports folder and document data that breaks the folder model. It runs in one
`BEGIN TRANSACTION READ ONLY` … `ROLLBACK` and only SELECTs. It prints one `RESULT|<check>|<count>` line per check,
followed by up to 50 sample rows.

| Check | What it finds |
|---|---|
| `parent_loops` | folders whose parent chain comes back to them (count = loops) |
| `orphan_folders` | folders whose parent id names no folder |
| `folder_parent_in_other_section` | folders whose parent lies in another section (cross-section links) |
| `document_folder_in_other_section` | documents whose folder lies in another section |
| `document_folder_missing` | documents whose folder id names no folder |
| `unhidden_below_hidden` | (member, folder) pairs where the folder lies below a folder hidden from the member but has no hide row of its own |
| `stored_counts_differ` | stored `nHierarchyDepth` / `nFileCount` / `nFileCountDescendant` that differ from a recount (SKIPPED when the columns do not exist) |

## Isolated test stack

```bash
bash tools/db-integrity/run-folder-integrity-check.sh etabella                      # the isolated copy
bash tools/db-integrity/run-folder-integrity-check.sh etabella_scratch_<name>       # a scratch database
```

The runner refuses to run in any of these cases:
- the database is any other name, including `etabella_tech_uuid` and the DigitalOcean `etabella.com.uuid`;
- the container is any other than `iso-postgres` on the stack's internal network;
- the SQL does not open READ ONLY, does not end with ROLLBACK, or contains a write.

It sets `default_transaction_read_only=on` and exits with 0 when nothing is found, 1 when problems are found, and 2 when it refuses or fails.

Test (TDD): `test/defects-fixture.sql` holds one of each defect. The test needs a NEW scratch database:

```bash
bash docker/isolated/db/make-scratch-db.sh etabella_scratch_integrity_<n>
bash tools/db-integrity/folder-integrity-check.test.sh etabella_scratch_integrity_<n>
```

## Production

`run-folder-integrity-check-prod.ps1 -OwnerSaidYes` runs against Vultr `etabella_tech_uuid` only, with the same refusals
and a read-only session. **Run it only with the owner's yes for that run.** Its output names cases and folders, so it
goes to `%TEMP%`, not into the repository.
