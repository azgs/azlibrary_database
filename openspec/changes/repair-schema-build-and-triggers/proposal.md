## Why

`add-weighted-search-vector` turned up three defects in `azlibConfigPG` and the
`metadata.azgs` triggers. None was part of that change, so they were moved
here when it was archived on 2026-12-03 (its tasks 4.3–4.5). This is a parked
record. Work on it has not started.

## What Changes

**1. `azlibConfigPG` cannot build a database from scratch.**
In `azlibConfigPG/schemas/01-public.sql`, `lineage` and `lineage_removed`
(lines 87 and 94) declare foreign keys to `collections(perm_id)`, but
`collections` is not created until line 103. A fresh install fails at the first
of them. This was found while building the test database for
`add-weighted-search-vector`. Fix: move both tables below `collections`.

**2. `metadata.keyword_trigger()` rejects records whose `keywords` is not an
array.**
The trigger calls `jsonb_array_elements()` on `keywords` and raises
`cannot extract elements from an object` for any other shape, so such a record
cannot be inserted at all. `metadata.search_vector()`, which builds
`kitchensink_search`, tolerates the shape. The two should agree, either by
making the trigger tolerant or by rejecting the shape explicitly with a clear
error. Item 3 resolves this as a side effect if it reuses `search_vector()`'s
handling.

**3. Retire the per-field tsvector triggers.**
`metadata.azgs` carries four `BEFORE INSERT OR UPDATE` row triggers that
recompute `title_search`, `author_search`, `keyword_search` and
`series_search` from `json_data` (`02-metadata.sql`). The author and keyword
triggers create a temp table on every row. (The task that recorded this said
"five"; the other two row triggers on the table, `geomupdate` and
`collectionsUpdate`, are not tsvector triggers and stay.) `migrations/README.md`
already notes that this trigger cost dominates any migration that touches many
rows. `kitchensink_search` showed that a generated column over an immutable
function does the same job with no trigger. Converting the four follows the
same pattern: preflight, migration, verify and a runbook, per
`migrations/README.md`.

## Capabilities

### New Capabilities
<!-- None. Revisit when continuing: item 3 changes how the per-field columns
are maintained and may warrant a delta to `metadata-search-index`. -->

### Modified Capabilities
<!-- None yet. -->

## Impact

- **Code:** `azlibConfigPG/schemas/01-public.sql` and `02-metadata.sql`; a
  new migration set under `migrations/` for item 3. `migrations/README.md`
  says the six row triggers recompute "`geom` and five `tsvector` columns".
  They recompute `geom` and four; the sixth, `collectionsUpdate`, maintains
  lineage. Update that note when item 3 lands.
- **API:** `azlibrary_api` still ranks `title`, `author`, `keyword` and
  `series` against the per-field columns. Item 3 must keep their contents
  identical, or record the difference as a deliberate change.
- **Rollout:** item 3 rewrites every row of `metadata.azgs` and takes a table
  lock, as the `kitchensink_search` migration did (about 15 s on prod). Dev
  first, then prod.
