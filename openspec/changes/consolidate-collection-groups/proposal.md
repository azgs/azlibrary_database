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

Retire 15 groups in two patches, by reassigning collections, never by touching a
`perm_id`.

**Patch 18** merges 12 legacy groups into 5 new ones:

| New group (abbrv) | Absorbs |
| --- | --- |
| Arizona Geological Survey - Contributed Reports (`AGCR`) | Contributed Reports (`AGCR`), Contributed Maps (`AGCM`), Miscellaneous Maps (`AGMM`) |
| Arizona Geological Survey - Outreach Publications (`OUTR`) | Poster Publications (`PPPP`), Down-To-Earth Series (`DTES`), Circulars (`AGSC`) |
| Arizona Geological Survey - Digital Maps (`AGDM`) | Digital Maps (`AGDM`), Map Series (`AGMS`) |
| Arizona Geological Survey - News (`NEWS`) | Fieldnotes Newsletters (`AGFN`), Arizona Geology Magazine (`GMAG`) |
| U.S. Bureau of Mines (`USBM`) | U.S. Bureau of Mines I.C. (`BMIC`), R.I. (`BMRI`) |

**Patch 19** merges 3 more groups into 2 that already exist (`AGCR` is created by
patch 18, `AGSP` is older). It inserts no groups:

| Existing group (abbrv) | Absorbs |
| --- | --- |
| Arizona Geological Survey - Contributed Reports (`AGCR`) | Troy L. Péwé Environmental Geology Collection (`PEGC`), Geologic Investiation Folio (`GGIF`; the stored name has that spelling) |
| Arizona Geological Survey Special Paper (`AGSP`) | Arizona Geological Survey Special Paper 9 (`AGS9`) |

The rule for patch 19, stated so it does not creep: a group moves into
Contributed Reports when its material was authored outside AZGS and filed as a
standalone report or map; a group that is one volume of a series moves into that
series. The evidence for each merge is in design.md (D7 and D9).

- **The metadata JSON is rewritten, not just the foreign key.**
  `metadata.collections_trigger()` resolves `collection_group_id` from
  `json_data->'collection_group'->>'name'` on every write to `metadata.azgs`, so
  a reassignment made only on `collections` is silently reverted by the next
  edit or re-sync. The migration changes `collection_group.name` (and `.id`
  where present) in the JSON; the trigger moves the foreign key.
- Two numbered schema patches, `azlibConfigPG/schemas/patches/18.sql` and
  `19.sql`, in the established shape for data changes: plain SQL, applied by
  hand, each with its own safeguards inline (backup tables, batching, a closing
  assertion block). Patch 19 has its own backup tables, so rolling back one patch
  cannot undo the other (design D8).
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
- **`SSGD`, `ADMM` and `OGPB` are not merged.** `SSGD` holds other state
  surveys' data (454 collections on the dev copy), `ADMM` is the mining site's
  collection, and `OGPB` is a distinct subject collection. The rule above does not
  reach them.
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

- **Data**: `public.collection_groups` (patch 18: 5 added, 12 removed; patch 19:
  3 removed, none added; on the prod copy 25 groups become 18, then 15);
  `collections.collection_group_id` and `metadata.azgs.json_data` for every
  collection in the affected groups. Read on the prod copy of 2026-12-16: patch
  18 moves 740 collections; patch 19 moves 16 (`PEGC` 3, `GGIF` 3, `AGS9` 10,
  of which 3 are removed test records). Each preflight re-reads these.
- **Externally visible**: group names change in the `/metadata` and
  `/collections` APIs, in the CSV export, and in the RIS and EndNote citation
  exports (which write the group name as the journal). Consumers that match on
  the old names will stop matching. This is the point of the change, and it
  needs the same Notify step as the relicense.
- **Clients, and the one real breakage**: the front end filters by group
  *abbreviation*, and the API answers `400 Collection group not recognized` for
  an abbreviation that no longer exists. Thirteen abbreviations disappear (ten
  with patch 18, `PEGC`, `GGIF` and `AGS9` with patch 19), so old bookmarked or
  scripted searches fail unless the API aliases them first. See "Consequences
  for clients" in design.md.
- **Ingest**: `azlibAdd` looks the group up by name and fails if it is not
  found. A metadata file still carrying a retired name will be rejected rather
  than silently filed under nothing.
- **Triggers**: every affected row fires the six `BEFORE` triggers on
  `metadata.azgs`, so the patch updates in batches.
- **Fresh installs**: the group seed in `01-public.sql` is changed to the
  consolidated groups (the five from patch 18, without `PEGC`, `GGIF` or `AGS9`,
  and with the `AGCR` and `AGDM` descriptions patch 19 sets), so a new database
  starts consolidated and both patches are no-ops on it.
- **Rollout**: dev first; production gated on the whole workflow. On production,
  patch 18 and then patch 19, back to back in one maintenance window, after the
  API alias change is live there.
