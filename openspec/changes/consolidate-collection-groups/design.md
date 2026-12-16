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

**Goals:** merge 12 legacy groups into 5 (patch 18) and 3 more into 2 existing
groups (patch 19); keep every `perm_id`; keep the two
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

### D7. A second patch for three more groups

After patch 18 was written and applied to dev, three more merges were proposed:
`PEGC` and `GGIF` into Contributed Reports (`AGCR`), and `AGS9` into Special
Papers (`AGSP`). They are delivered as `patches/19.sql`, not as an edit to 18:
dev already has 18 applied, re-copying dev from prod costs a 54-minute prod
outage, and an edited patch would no longer be the file that ran. On production
patch 18 runs first and patch 19 follows in the same window. Patch 19 assumes 18
has run and stops with a clear message if `AGCR` (by name) does not exist, so it
cannot be run first by mistake.

The rule, so it does not creep: a group moves into Contributed Reports when its
material was **authored outside AZGS and filed as a standalone report or map**.
`SSGD` (454 collections of other surveys' data on the dev copy), `ADMM` and
`OGPB` do not meet it and are deliberately not merged.

### D8. Patch 19 has its own backups, and its own copy of the engine

Patch 18's commented ROLLBACK restores everything it finds in
`public.collection_groups_backup_consolidate` and
`metadata.azgs_backup_consolidate`. If patch 19 wrote into the same tables, a
rollback of 18 would also undo 19, and the reverse. Patch 19 therefore uses
backup tables with a distinct suffix. It reuses patch 18's engine adapted to the
smaller mapping: a preflight (including the check that each record's JSON group
name matches its group), temporary target and mapping tables, a batched JSON
rewrite with a commit per batch, the foreign-key update, a guarded delete, closing
assertions that raise, and a commented ROLLBACK block. The cost is roughly 450
duplicated lines, accepted as the price of the patches convention (plain SQL
applied by hand); a fix to one patch must be considered for the other.

### D9. The evidence for each merge, and what patch 19 changes besides

Read on the dev copy of prod (2026-12-16), read only:

- **`PEGC` and `GGIF` into `AGCR`.** 3 collections each, all public, so `AGCR`
  goes from 250 to 256 public. `AGCR`'s own description (set by patch 18) is
  "Geologic reports and maps drafted by geologists not affiliated with AZGS", which
  matches. Two `PEGC` records (2012, T. L. Péwé) already carry series `CM-12-B`
  and `CM-12-C`, that is Contributed Maps, which patch 18 already moved into
  `AGCR`. The two groups are mislabelled today: `PEGC` holds a record in the
  "Geologic Investigation Folio" series (Folio of the Tempe Quadrangle, 1986),
  while `GGIF` holds Karlstrom 1974 "Geology of Northern Arizona", Loghry 1980 on
  uranium in plutonic rocks, and Christenson 1978 (McDowell Mountains,
  `GI-Folio-1`); its stored description covers only the last.
- **`AGS9` into `AGSP`.** `AGS9` holds 10 collections: 7 public chapters of
  Special Paper 9 (2014, the Industrial Minerals Forum compendium) and 3 removed
  test records, which move with the group and change nothing visible. `AGSP`
  already holds two chapters of the same volume ("Special Paper #9, Chapter 8" and
  "Chapter 9"), so that volume is split across both groups today. `AGSP` goes from
  13 to 20 public.
- **Costs.** The named Péwé collection loses its own dropdown entry; the
  mitigation is naming him in `AGCR`'s description and in the About entry, and
  author and title search still find the records. "Contributed Reports" stretches
  to cover them. The `PEGC-`, `GGIF-` and `AGS9-` prefixes stay on their
  `perm_id`s, as with every other merge here.

Patch 19 also sets two descriptions, idempotently, writing the old values to its
backup table for the rollback: `AGCR` becomes "Geologic reports and maps drafted
by geologists not affiliated with AZGS, including the former Contributed Maps and
Miscellaneous Maps series, the Troy L. Péwé environmental geology folios and the
Geologic Investigation Folio." and `AGDM` becomes "Digital maps published by AZGS,
including the former Map Series." The words "thematic environmental geology maps"
come out of `AGDM` because that material is Péwé-type and is leaving for `AGCR`;
patch 18 wrote the old text and is left as it is. **The `AGSP` description is not
changed by this plan.** The stored text reads like Contributed Reports wording
("Geologic reports or maps frequently produced by non-AZGS geo…") and does not
describe Special Papers, and the group now also holds Special Paper 9. It needs
text from the user (task 6.3); patch 19 leaves it alone until it is supplied.

### D10. Patch 19 reuses existing rows, so no ids change for the targets

Patch 18 gives every target a fresh row (D2). Patch 19's targets already exist:
`AGCR` was created by patch 18 and `AGSP` is older, so their collections keep
their group ids and only the three retired groups' collections move. The JSON
`collection_group.id` is rewritten only where that key exists, as in patch 18.
Closing assertions: no collection lost its group; `PEGC`, `GGIF` and `AGS9` no
longer exist; `AGCR` and `AGSP` grew by exactly the number of collections moved;
`perm_id`s are unchanged; every other group, including those patch 18 created, is
unchanged; the foreign key and the JSON agree. Like patch 18 it is idempotent.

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
| Old links and scripts return a 400 (React shows a generic error banner; the select probably reads "All Collections" while the failed query named the old group, not read in full) | Ten abbreviations vanish with patch 18: AGCM, AGMM, PPPP, DTES, AGSC, AGMS, AGFN, GMAG, BMIC, BMRI. Patch 19 retires three more: PEGC, GGIF, AGS9 | **Breaks** |
| Searches on `AGCR` and `AGDM` return the merged set (for example 146 becomes 252 on the dev copy). With patch 19, `AGCR` also takes 6 more and `AGSP` takes 10 (7 public) from `AGS9` | These abbreviations are reused by the merged groups | Silent change |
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

Add a small alias table (the 13 retired abbreviation-to-group rows: the ten from
patch 18, plus `PEGC` and `GGIF` to `AGCR` and `AGS9` to `AGSP` from patch 19) that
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
2. Patches 18 and 19 on production, back to back in one window.
3. Optional React change (sort the dropdown by name).

Reversing 1 and 2 leaves every old link returning a 400 from the moment the
patch finishes.

### C3. Not changed

Patch 18 keeps `AGCR` and `AGDM` for two of the new groups, and patch 19 merges
into `AGCR` and `AGSP` without changing either abbreviation. Giving every new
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
- **Two copies of the engine.** Patches 18 and 19 duplicate about 450 lines
  (D8). A defect found in one must be checked in the other.
- **Dev is ahead of prod.** Dev has patch 18 applied; prod has neither. Patch 19
  is rehearsed on dev after 18; on prod the pair has never run together until the
  maintenance window, so the preflight for 19 is read on prod *before* 18 runs and
  the window follows the dev order exactly.
- **Abbreviation choice.** `OUTR`, `NEWS` and `USBM` are new three-to-four
  letter prefixes and appear in future `perm_id`s. They were chosen to be
  unlike any existing prefix.
