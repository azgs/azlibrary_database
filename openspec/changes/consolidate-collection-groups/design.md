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

This decision is about **ingest only**. Rejecting a write is safe; rejecting a
read breaks users. For search the opposite holds, see "Consequences for
clients".

### D6. Near-collision with `Digital Geologic Maps`

The new "Arizona Geological Survey - Digital Maps" sits beside the unmerged
"Arizona Geological Survey Digital Geologic Maps" (`ADGM`). They are different
series. The preflight prints both so nobody merges the wrong pair by reading a
list quickly.

## Consequences for clients

Read from `azlibrary_react`, `azlibrary_admin` and `azlibrary_api` on the
branches checked out on 2026-12-16 (feature branches, so the deployed code may
differ). Nothing in those repositories was changed.

**The client contract is abbreviations, not names.** The React dropdown is
filled from `GET /dicts/collection_groups` and sends the group's *abbreviation*
as `collection_group`, with `ADMM` and `!ADMM` used to split the two site
variants. `metadata.model.js` `verifyCollectionGroups()` requires each value to
match exactly one `collection_group_abbrv` (case-sensitive) and rejects the
request with `400 "Collection group not recognized"` otherwise, including for
`!`-prefixed exclusions.

| Effect | Cause | Severity |
| --- | --- | --- |
| Old links and scripts return a 400 (React shows a generic error banner; the select probably reads "All Collections" while the failed query named the old group, not read in full) | Ten abbreviations vanish: AGCM, AGMM, PPPP, DTES, AGSC, AGMS, AGFN, GMAG, BMIC, BMRI | **Breaks** |
| Searches on `AGCR` and `AGDM` return the merged set (for example 146 becomes 252 on the dev copy) | Both abbreviations are reused by the new groups | Silent change |
| Searches on `AGCR` or `AGDM` may error for about 30 seconds during the patch | Old and new rows briefly share an abbreviation and the lookup expects exactly one row (inferred from `db.one`, not tested) | Transient |
| Citation exports (RIS `JO -`, EndNote `%J`), the Item page, and the CSV export show new group names | `Metadata.js`, `Item.js` and `csv.js` print `collection_group.name` | Intended, but visible |
| Dropdown order changes | It sorts by abbreviation; `NEWS`, `OUTR`, `USBM` land elsewhere | Cosmetic |
| New collections in merged groups get `OUTR-`, `NEWS-` or `USBM-` prefixes beside old ones | `make_perm_id()` uses the group's current abbreviation | Cosmetic |

**Unaffected:** the `ADMM` site split (that group is untouched); item pages and
permalinks (they use `perm_id`); the admin app, which builds its dropdown from
the API, sends the group *name*, has no group-based search, and cannot be
confused by the new names; and anything that parses a `perm_id` prefix, of
which none was found in any of the three repositories.

### C1. Resolve retired abbreviations in the API's search path

Add a small alias table (the 12 retired abbreviation-to-new-group rows) that
`verifyCollectionGroups()` and the `collection_group` filter consult, so an old
link or script returns the merged group's results instead of a 400. Ingest
keeps rejecting retired names (D5). This is a change in `azlibrary_api`, not in
this repository, and it is the only mitigation for non-React consumers, since a
fix inside React alone would not help scripts or direct API users.

*Alternative: remap in React before sending.* Rejected as the sole fix: it
does nothing for bookmarks that reach the API directly or for scripted
consumers.

*Alternative: accept the breakage and notify.* Possible, but the cost lands on
people who cannot be reached, and the fix is small.

### C2. Order of deployment

1. `azlibrary_api` change that aliases retired abbreviations.
2. Patch 18 on production.
3. Optional React change (sort the dropdown by name).

Reversing 1 and 2 leaves every old link returning a 400 from the moment the
patch finishes.

### C3. Not changed

The patch keeps `AGCR` and `AGDM` for two of the new groups. Giving every new
group a fresh abbreviation would remove the silent change above, but would
retire two more abbreviations and add two more aliases; the reuse is kept
because it keeps `perm_id`s that already begin `AGCR-` and `AGDM-` consistent
with their group.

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
