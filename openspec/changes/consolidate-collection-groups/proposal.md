## Why

`collection_groups` has 27 rows and most are series titles, not funding or
project groupings. The table's own comment says a group is "the overarching
funding/project" a collection was gathered under; in practice a reader browsing
AZLIB meets *Contributed Maps*, *Contributed Reports* and *Miscellaneous Maps*
as three groups when they are one editorial line, and the same for two
newsletters, two Bureau of Mines series and two digital-map series.

Consolidation has been avoided because `perm_id` is built from the group's
abbreviation (`make_perm_id()`), which makes the group look like part of a
collection's identity. It is not. The prefix is written once, at insert, and
nothing afterwards reads it back: group membership lives in
`collections.collection_group_id`, and `perm_id` is an opaque unique key that
`lineage`, the archive lookup and the metadata JSON all reference whole. The
coupling is a naming convention, not a constraint, and it can be relaxed without
renaming a single identifier.

## What Changes

Merge 12 legacy groups into 5, by reassigning collections, never by touching a
`perm_id`:

| New group (abbrv) | Absorbs |
| --- | --- |
| Arizona Geological Survey - Contributed Reports (`AGCR`) | Contributed Reports (`AGCR`), Contributed Maps (`AGCM`), Miscellaneous Maps (`AGMM`) |
| Arizona Geological Survey - Outreach Publications (`OUTR`) | Poster Publications (`PPPP`), Down-To-Earth Series (`DTES`), Circulars (`AGSC`) |
| Arizona Geological Survey - Digital Maps (`AGDM`) | Digital Maps (`AGDM`), Map Series (`AGMS`) |
| Arizona Geological Survey - News (`NEWS`) | Fieldnotes Newsletters (`AGFN`), Arizona Geology Magazine (`GMAG`) |
| U.S. Bureau of Mines (`USBM`) | U.S. Bureau of Mines I.C. (`BMIC`), R.I. (`BMRI`) |

- **The metadata JSON is rewritten, not just the foreign key.**
  `metadata.collections_trigger()` resolves `collection_group_id` from
  `json_data->'collection_group'->>'name'` on every write to `metadata.azgs`, so
  a reassignment made only on `collections` is silently reverted by the next
  edit or re-sync. The migration changes `collection_group.name` (and `.id`
  where present) in the JSON; the trigger moves the foreign key.
- One numbered schema patch, `azlibConfigPG/schemas/patches/18.sql`, in the
  established shape for data changes: plain SQL, applied by hand, with its own
  safeguards inline (backup tables, batching, a closing assertion block).
- Retire the emptied groups once nothing references them.
- State in the spec that a `perm_id` prefix is a historical label and carries no
  group semantics, so that no tool or reader derives a group from it.

Explicitly **not** in this change:

- **No `perm_id` is rewritten.** Existing prefixes (`AGMM-...`, `BMRI-...`) stay
  as they are. After this change a collection's prefix may differ from its
  group's abbreviation. That is intended.
- **`Arizona Geological Survey Digital Geologic Maps` (`ADGM`) is not merged.**
  It is a different series from `Digital Maps` (`AGDM`) and was not in the
  mapping. Its name is the nearest to the new `Digital Maps` group, so it is
  called out in the design.
- **No change to how new `perm_id`s are built.** New collections take their
  group's current abbreviation, as before.
- **No alias table for retired group names in this repository.** Ingest
  deliberately rejects them. The read path is different: old search links and
  scripts break unless `azlibrary_api` resolves retired abbreviations, which is
  a companion change in that repository. See "Consequences for clients" in
  design.md.

## Capabilities

### New Capabilities

- `collection-groups`: what a collection group is, that membership is
  determined by the metadata record, and that the `perm_id` prefix is a frozen
  label independent of group.

### Modified Capabilities

(none)

## Impact

- **Data**: `public.collection_groups` (5 groups added, 12 removed);
  `collections.collection_group_id` and `metadata.azgs.json_data` for every
  collection in the affected groups. The count is not known: database access
  was unavailable while drafting, so the preflight establishes it.
- **Externally visible**: group names change in the `/metadata` and
  `/collections` APIs, in the CSV export, and in the RIS and EndNote citation
  exports (which write the group name as the journal). Consumers that match on
  the old names will stop matching. This is the point of the change, and it
  needs the same Notify step as the relicense.
- **Clients, and the one real breakage**: the front end filters by group
  *abbreviation*, and the API answers `400 Collection group not recognized` for
  an abbreviation that no longer exists. Ten abbreviations disappear, so old
  bookmarked or scripted searches fail unless the API aliases them first. See
  "Consequences for clients" in design.md.
- **Ingest**: `azlibAdd` looks the group up by name and fails if it is not
  found. A metadata file still carrying a retired name will be rejected rather
  than silently filed under nothing.
- **Triggers**: every affected row fires the six `BEFORE` triggers on
  `metadata.azgs`, so the patch updates in batches.
- **Fresh installs**: the group seed in `01-public.sql` is changed to the five
  consolidated groups, so a new database starts consolidated and patch 18 is a
  no-op on it.
- **Rollout**: dev first; production gated on the whole workflow.
