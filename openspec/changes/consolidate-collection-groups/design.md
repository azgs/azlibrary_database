## Context

`collection_groups` is referenced from two places that must agree:

- `collections.collection_group_id`, an FK
- `metadata.azgs.json_data->'collection_group'`, a `name` and an optional `id`

`metadata.collections_trigger()` (a `BEFORE INSERT OR UPDATE` on `metadata.azgs`)
looks the group up **by name** in the JSON and writes the result to
`collections.collection_group_id`. The JSON is therefore the input and the FK is
derived; `azlibAdd` works the same way, resolving the id from
`metadata.collection_group.name` before it inserts.

`perm_id` is built once, by `make_perm_id()`, from `collection_group_abbrv`,
and never recomputed. It is referenced whole by `lineage`, the archive lookup
(`archiver.js`), the temporary GDB schema name (`gdb.js`) and
`json_data->'identifiers'`. Nothing parses the prefix back into a group.

## Goals / Non-Goals

**Goals:** merge 12 legacy groups into 5; keep every `perm_id`; keep the two
representations in agreement; make the migration provable before it touches
production.

**Non-Goals:** renaming identifiers; changing how new `perm_id`s are built; a
general group-aliasing mechanism.

## Decisions

### D1. Rewrite the JSON, and let the trigger move the FK

Updating `collections.collection_group_id` alone would be reverted by the next
write to that collection's metadata, because the trigger recomputes it from the
JSON name. So the migration sets `collection_group.name` (and `.id` where the
key exists) in `metadata.azgs.json_data`, and the existing trigger moves the
FK. A direct `UPDATE collections` follows for any collection with no
`metadata.azgs` row, and the verify script asserts the two agree for all rows.

The new groups must exist *before* the JSON is rewritten: an unmatched name
makes the trigger assign a null group, silently.

### D2. All five target groups are new rows

Two targets reuse an old abbreviation (`AGCR`, `AGDM`) and could be renamed in
place. That would give a mixed procedure: two renames and three inserts, with
the in-place rows needing the same JSON rewrite anyway. Instead every target is
a fresh row, every legacy group is deleted, and one table-driven pass handles
all twelve moves. The cost is that collections in the old Contributed Reports
and Digital Maps groups get a new `collection_group_id`; nothing external
should hold a group id, and the verify script checks the API-visible name.

`collection_group_abbrv` is not unique, so the old and new `AGCR` can coexist
briefly. They do not coexist afterwards: the old row is deleted.

### D3. Table-driven and idempotent

The mapping lives in one temporary table at the top of the patch. Re-running
finds every collection already in a target group and changes nothing, and the
`INSERT` of the new groups is `ON CONFLICT (collection_group_name) DO NOTHING`.

### D3a. Delivered as `schemas/patches/18.sql`, not under `migrations/`

The design team's established procedure for changing a live database is the
numbered patch under `azlibConfigPG/schemas/patches/`; the `migrations/`
directory is a recent departure and is not used here. Consequences:

- Patches are plain SQL applied by hand, so the `-v target_db=` guard of the
  `migrations/` scripts is not available and is not reproduced. The patch
  instead opens with a `RAISE NOTICE` of `current_database()`, and the
  header says to run it against `devazlib` first.
- There is no separate preflight or verify file. Read-only count queries sit
  at the top of the patch inside a commented block to run first, and the patch
  ends with a `DO` block that raises if any assertion fails, so a bad outcome
  stops `psql` (with `ON_ERROR_STOP`) instead of being left for someone to
  check. The JSON rewrite commits in batches, so a failure does not roll back
  by itself; the patch carries a commented ROLLBACK block that restores from the
  backup tables, and that block was exercised against a scratch database.
- Patches 13 onward do not bump `public.version`; neither does this one.
- A fresh database is built from `01-public.sql`, not the patches, so that
  seed is updated too (task 3.1).

### D4. Backup before delete

The patch snapshots, once and preserved across re-runs:
`public.collection_groups_backup_consolidate` (the 12 legacy rows, including
their descriptions) and `metadata.azgs_backup_consolidate`
(`collection_id`, the old `collection_group` object). Deleting a group is the
one step that cannot be undone from the data alone.

### D5. Retired names are not aliased

A metadata file still carrying "Contributed Maps" will be rejected by
`azlibAdd` (`db.one` throws on no match). That is preferred to an alias that
files it silently under a group its author did not choose, and it is cheap to
fix at the source. `azlibConvert/db.js` reads `public.initial_group_mapping`,
which patch 6 dropped; that is a pre-existing defect and is left alone.

### D6. Near-collision with `Digital Geologic Maps`

The new "Arizona Geological Survey - Digital Maps" sits beside the unmerged
"Arizona Geological Survey Digital Geologic Maps" (`ADGM`). They are different
series. The preflight prints both so nobody merges the wrong pair by reading a
list quickly.

## Risks / Trade-offs

- **Prefix no longer matches group.** `AGMM-...` collections live in
  "Contributed Reports". Accepted, and recorded in the spec.
- **Unknown row count.** Measured by the preflight; no figure goes in the
  runbook until it has been.
- **Trigger cost.** Six `BEFORE` triggers fire per row; batch by `metadata_id`.
- **Consumers matching on old names** (front-end filters, saved links) break.
  Same Notify step as the relicense.
- **Abbreviation choice.** `OUTR`, `NEWS` and `USBM` are new three-to-four
  letter prefixes and appear in future `perm_id`s. They were chosen to be
  unlike any existing prefix.
