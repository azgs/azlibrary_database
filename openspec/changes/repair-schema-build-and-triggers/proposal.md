## Why

Two finished changes turned up defects in `azlibConfigPG` and in the
`metadata.azgs` schema and triggers that were outside their own scope. They
were moved here when those changes were archived on 2026-12-03 so they stay
visible:

- items 1–3 from `add-weighted-search-vector` (its tasks 4.3–4.5);
- items 4–5 from `ranked-metadata-search` in `azlibrary_api` (its follow-ups
  4.2 and 4.3).

This is a parked record. Work on it has not started.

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

**4. Nothing enforces one metadata row per collection.**
`metadata.azgs` is 1:1 with `public.collections` in the data (confirmed on
dev during `ranked-metadata-search`: 50 rows, 50 distinct collections), but
the only unique index is the `metadata_id` primary key. Add
`UNIQUE (collection_id)`, after a preflight shows no duplicates on each
database. The API's `q` join is deliberately unaggregated, so a duplicate
would show up as a repeated result. Once the constraint exists, the API's
per-field rank joins can drop their `sum(...) GROUP BY`. That is a follow-on
in `azlibrary_api`.

**5. Author search reads only `authors[].person`.**
Author objects carry `person`, `givenname`, `surname` and `organization`, but
`metadata.author_trigger()` and `metadata.search_vector()` both read only
`person`. A record such as `{"person": "", "surname": "Sherer",
"givenname": "R.", "organization": "Bear Creek Mining CO"}` cannot be found by
`author` or `q`. Measured during `ranked-metadata-search`: **344 collections
on prod**, 45 on dev. Fix by falling back to `surname`/`givenname` and then
`organization` when `person` is blank, in both functions. Do this together
with item 3, because both rewrite the same columns.

Measured at the same time, but not search defects: about 11,500 prod
collections carry placeholder author records with every field null. That is
missing metadata, and no query change fixes it. Seven author entries are bare
strings rather than objects ("Test Dummy", "Callme Ishmael", "ddm"); they look
like leftover test records.

## Capabilities

### New Capabilities
<!-- None. Revisit when continuing: items 3 and 5 change how the search
columns are built and what they hold, and likely warrant a delta to
`metadata-search-index`. -->

### Modified Capabilities
<!-- None yet. -->

## Impact

- **Code:** `azlibConfigPG/schemas/01-public.sql` and `02-metadata.sql`; a
  new migration set under `migrations/` for item 3. `migrations/README.md`
  says the six row triggers recompute "`geom` and five `tsvector` columns".
  They recompute `geom` and four; the sixth, `collectionsUpdate`, maintains
  lineage. Update that note when item 3 lands.
- **API:** `azlibrary_api` still ranks `title`, `author`, `keyword` and
  `series` against the per-field columns. Item 3 alone must keep their
  contents identical. Item 5 changes `author_search` and `kitchensink_search`
  on purpose. Record that change and its count (344 on prod) in the change's
  verify step, so the two effects aren't confused.
- **Rollout:** items 3 and 5 rewrite every row of `metadata.azgs` and take a
  table lock, as the `kitchensink_search` migration did (about 15 s on prod). Dev
  first, then prod.
