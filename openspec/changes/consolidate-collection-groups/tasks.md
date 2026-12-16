## 1. Patch

- [x] 1.1 `azlibConfigPG/schemas/patches/18.sql`, header comment stating its
      purpose, to run against `devazlib` first, and that it is idempotent.
- [x] 1.2 Commented read-only block at the top to run beforehand: each of the
      12 legacy groups with its collection and `metadata.azgs` row counts;
      collections whose FK and JSON group disagree; collections with no
      `metadata.azgs` row; `Digital Geologic Maps` (`ADGM`) shown as untouched.
- [ ] 1.3 **Run that block against `devazlib` and `azlibrary` and read it
      before writing any expected figure anywhere.**
      **`devazlib` done 2026-12-16** (read-only): 12 legacy groups holding 732
      collections, every one with exactly one `metadata.azgs` row (so 732
      metadata rows). By target: Contributed Reports 251 (AGCR 145, AGCM 83,
      AGMM 23), Outreach 70 (PPPP 37, DTES 20, AGSC 13), Digital Maps 80
      (AGDM 46, AGMS 34), News 207 (GMAG 200, AGFN 7), U.S. Bureau of Mines 124
      (BMRI 92, BMIC 32). No FK/JSON disagreement, no collection without a group,
      none without a metadata row, and no target name exists yet. `Digital
      Geologic Maps` (ADGM) is present and untouched. Group names on dev match
      the seed exactly. **`azlibrary` (prod) not yet run.**
      **Re-run 2026-12-16 on the fresh prod copy** (taken 09:52, so prod's
      figures as of then; the 732 above was the stale dev): 12 legacy groups
      holding **740** collections, again 1:1 with metadata rows. By target:
      Contributed Reports 252 (AGCR 146, AGCM 84, AGMM 22), Outreach 71 (PPPP
      38, DTES 20, AGSC 13), Digital Maps 82 (AGDM 48, AGMS 34), News 211 (GMAG
      204, AGFN 7), U.S. Bureau of Mines 124 (BMRI 92, BMIC 32). Otherwise the
      same: no FK/JSON disagreement, no ungrouped collection, none without a
      metadata row, no target name present, ADGM untouched, 25 groups. The
      preflight has still not been run against `azlibrary` itself.
- [x] 1.4 Mapping table and idempotent insert of the five target groups.
- [x] 1.5 Backups, written once: `public.collection_groups_backup_consolidate`
      (the 12 legacy rows) and `metadata.azgs_backup_consolidate`
      (`collection_id`, old `collection_group` object).
- [x] 1.6 Batched rewrite of `collection_group.name` (and `.id` where present)
      in `metadata.azgs`, by `metadata_id`.
- [x] 1.7 Direct FK update for collections with no `metadata.azgs` row.
- [x] 1.8 Delete the 12 legacy groups, refusing to delete any still referenced.
- [x] 1.9 Closing `DO` block asserting: no collection in a legacy group; none
      newly left with a null group (any that already had none are reported by
      the preflight, not failed); FK and JSON agree for every row; collection count and
      the set of `perm_id`s unchanged; every `lineage` row still resolves;
      groups outside the mapping untouched. Raises on any violation.

## 2. Prove it

- [x] 2.1 Apply to a throwaway copy or `devazlib`; confirm the closing block
      passes and the preflight counts match what moved.
      **Done on a scratch Postgres database only** (1,378 collections, 26
      groups, the real `collections_trigger` from patch 13, batches crossing
      the 500-row boundary). `devazlib` and `azlibrary` have not been touched,
      and task 1.3 (running the preflight against them) is **not** done; it
      needs database access.
- [x] 2.2 Apply it a second time and confirm it changes 0 rows.

## 3. Keep new databases and docs consistent

- [x] 3.1 `01-public.sql`: replace the 12 legacy seed inserts with the five
      consolidated groups (name, description, abbreviation).
- [x] 3.2 Comment on `make_perm_id()` and on the `collection_groups` table in
      `01-public.sql`: the prefix is the group at creation time and carries no
      later meaning.
- [x] 3.3 `azlibAdd/README.md` and `azlibConvert/README.md`: update the example
      `collection_group` block and list the valid group names.

## 4. Rollout

- [ ] 4.1 Dev, then prod.
      **Dev applied 2026-12-16** (about 36 s): 732 metadata rows rewritten, 0
      moved directly, 12 groups deleted, closing assertions passed. Checked
      independently afterwards: 23,004 collections and an identical `perm_id`
      checksum before and after; 26 groups became 19; the five targets hold
      251 / 70 / 80 / 207 / 124 collections; no legacy group remains; no
      FK/JSON disagreement; backups hold 12 groups and 732 collections.
      **Fresh-dev apply, 2026-12-16 (patch 18 on the prod copy):** the first
      attempt aborted at step 3 (insert of the five target groups) with a
      duplicate key on `collection_groups_pkey`. It had written only the two
      backup tables; collections, groups and JSON were unchanged. The cause is
      **not determined**: the sequence read 25 with max id 25, and a replay of
      the same insert inside a rolled-back transaction succeeded, as did the
      second attempt, with no code change. Result of the second attempt: 740
      metadata rows rewritten, 0 moved directly, 12 groups deleted, assertions
      passed; independently: 23,902 collections with an identical `perm_id`
      checksum, 25 groups became 18, targets hold 252 / 71 / 82 / 211 / 124,
      no FK/JSON disagreement. Watch for the same abort on prod; the patch is
      safe to re-run.
      Earlier note, now superseded: `devazlib` was then replaced with a fresh copy
      of prod (taken 2026-12-16 09:52, 23,902 collections, unconsolidated), so
      patch 18 is **not** applied on the current dev and must be re-run there
      as the rehearsal (done, see above). The previous dev, with patch 18
      applied, was kept as `devazlib_old` and has since been removed.
      **Prod not yet done.** Unrelated finding on dev, left alone: 15,302
      untouched rows (all Arizona Department of Mines and Mineral Resources)
      carry `collection_group.id` 22, the id of Digital Geologic Maps, while
      their group is id 21. The id key is stale on those rows; the patch only
      writes `.id` where it exists on a row it moves, and none of the 732 had
      one.
      Original text follows. Notify API and front-end consumers first: group names
      change in `/metadata` and `/collections`, and anything matching the old
      names stops matching. Prod is gated on the whole workflow.

## 5. Clients (read from azlibrary_react, azlibrary_admin and azlibrary_api)

- [ ] 5.1 **Companion change in `azlibrary_api`:** alias the 13 retired
      abbreviations (the ten from patch 18, plus `PEGC`, `GGIF` and `AGS9` from
      patch 19) to their groups in the metadata search path
      (`verifyCollectionGroups()` and the `collection_group` filter, include and
      `!` exclusion), so old links and scripts return results instead of a 400.
      Ingest keeps rejecting retired names. **Proposed, implemented and pushed
      there as `alias-retired-collection-groups` (commit `91adbcb`) for the ten of
      patch 18 only; it needs the three entries from patch 19 (task 6.10).** Do
      not edit that repository from this change.
- [ ] 5.2 **Gate production on 5.1.** Deploy order is API alias, then patches 18
      and 19, then any React change. Add this to the production step so a patch is
      not run first.
- [ ] 5.3 On dev, request `/metadata?collection_group=PPPP` and confirm it
      returns the Outreach group's results once 5.1 is in, and that today
      (without it) it returns the 400. Record both.
- [ ] 5.4 Run the production patch at a quiet time and expect searches on
      `AGCR` and `AGDM` to possibly error for about 30 seconds while the old and
      new rows coexist. Confirm that on dev if it can be observed.
- [ ] 5.5 **Optional, `azlibrary_react`:** sort the dropdown by name rather than
      abbreviation, since abbreviations now carry less meaning. No change is
      required for the new groups to appear.
- [ ] 5.6 Notify, before production: the thirteen retired abbreviations and where
      each goes; that `AGCR`, `AGDM` and `AGSP` now mean the merged set; that CSV, RIS
      and EndNote exports carry the new group names; and that new `perm_id`s in
      merged groups use `OUTR`, `NEWS` or `USBM` prefixes while existing ones are
      unchanged.

## 6. Patch 19: merge `PEGC` and `GGIF` into `AGCR`, `AGS9` into `AGSP` (planned, not started)

Everything here is unchecked on purpose. The figures below were read on the
dev copy of prod on 2026-12-16 and **must be re-read in patch 19's own
preflight**: `PEGC` 3 and `GGIF` 3 (all public), `AGS9` 10 (7 public, 3 removed
test records), so `AGCR` 250 to 256 public and `AGSP` 13 to 20 public. Prod has 25
groups; patch 18 takes it to 18 and patch 19 to 15.

- [x] 6.1 Write `azlibConfigPG/schemas/patches/19.sql` from `18.sql`, header
      stating its purpose, that it assumes patch 18 has run, that it runs against
      `devazlib` first, and that it is idempotent. It inserts no groups and stops
      with a clear message if `Arizona Geological Survey - Contributed Reports`
      does not exist.
- [x] 6.2 Its commented preflight: each of the three groups with its collection,
      public, removed and `metadata.azgs` row counts; collections whose FK and
      JSON group disagree; collections with no metadata row; the target groups
      shown as untouched; `ADGM`, `SSGD`, `ADMM` and `OGPB` shown as outside the
      mapping.
- [ ] 6.3 **Deferred by the user (2026-12-16; the Bulletins/Special Papers overlap is being settled offline): the Special Papers (`AGSP`)
      description.** The stored text does not describe Special Papers and the group
      now also holds Special Paper 9 (design D9). Patch 19 leaves the `AGSP`
      description alone until this is supplied.
- [x] 6.4 Its own backup tables, with a suffix different from patch 18's (design
      D8): the three retired groups, each moved collection's old group id and
      `collection_group` object, and the old `AGCR` and `AGDM` descriptions.
- [x] 6.5 Batched JSON rewrite (a commit per batch), the FK update, the guarded
      delete of the three groups, the idempotent `AGCR` and `AGDM` description
      updates (text in design D9), and a commented ROLLBACK block restoring from
      its own backups.
- [x] 6.6 Closing assertions that raise (design D10): no collection lost its group;
      the three groups no longer exist; `AGCR` and `AGSP` grew by exactly the number
      moved; `perm_id`s unchanged; every other group unchanged; FK and JSON agree.
- [x] 6.7 Prove it on a scratch Postgres database as for patch 18 (the fixture and
      harness were in the session scratchpad: `fixture.sql`, `seed_groups.sql`,
      `trigger_fn.sql`, `replay.sql`, `rollback.sql`; if they have been cleared,
      rebuild from patch 13's trigger): apply patch 18 then 19, apply 19 a second
      time and confirm it changes 0 rows, and exercise the ROLLBACK block.
      **Done 2026-12-16** on a scratch local database (Postgres 17, a small fixture
      with a stand-in for `collections_trigger()` that resolves the group by name
      and stores null when nothing matches; 1,400 filler rows so the retired groups'
      metadata rows span three batches): patch applied (`PEGC` 2, `GGIF` 2, `AGS9` 3
      collections moved; `AGCR` 1 to 5, `AGSP` 2 to 5; perm_id hash unchanged; the
      collection with no `collection_group.id` key kept none; `AGSP` description
      untouched; the one collection with no metadata row moved directly); a second
      run changed 0 rows and reported all assertions passed; the commented ROLLBACK
      block restored the exact starting state, and re-applying afterwards gave the
      same result as the first apply; run against a database with no `AGCR` it
      stopped with "Has patch 18 been run?" before creating any backup table or
      changing anything. **Not tested:** the real `collections_trigger()`, and
      anything on `devazlib` or `azlibrary`.
- [x] 6.8 Update `01-public.sql`: remove the `PEGC`, `GGIF` and `AGS9` seed rows and
      set the `AGCR` and `AGDM` descriptions to the text patch 19 writes.
- [x] 6.9 Dev: run patch 19's preflight, then apply it, on `devazlib` (already at
      patch 18). **Needs a fresh explicit go-ahead from the user for the write;
      the earlier approval to write to dev does not carry over.** Verify
      independently afterwards, as for patch 18.
      **Done 2026-12-16** on `devazlib` (the fresh copy of prod at patch 18), with the
      user's explicit go-ahead in that turn. Preflight first (read only): `PEGC` 3,
      `GGIF` 3, `AGS9` 10 collections, none with a missing metadata row, no FK/JSON
      disagreement, no collection without a group. Applied with `psql -f 19.sql` in
      autocommit mode: 3 groups retired, 16 metadata rows rewritten in 1.3 s, 0 moved
      directly, 2 descriptions updated, all assertions passed. Verified afterwards
      in a separate read-only session: groups 18 to 15; collections 23,902 before and
      after; the `perm_id` hash identical; the 16 records now sit in `AGCR` (6) and
      `AGSP` (10); public and current counts `AGCR` 256 and `AGSP` 20; 0 FK/JSON
      disagreements; 0 collections without a group; `AGSP` description unchanged;
      backups hold 3 groups, 2 descriptions and 16 metadata rows. The API and React
      checks on dev are still to do (tasks 5.x, and the React change's 5.x).
- [ ] 6.10 Follow-ups in other places, each its own change and **not** done from
      here:
      - `azlibrary_api` `alias-retired-collection-groups`: the retired-abbreviation
        map grows from ten to thirteen entries (`PEGC` and `GGIF` to `AGCR`,
        `AGS9` to `AGSP`), the test that says "ten" and the spec text change, and it
        must still be live on prod before either patch.
      - `azlibrary_react` `hide-empty-groups-update-about`: the About list shows 13
        groups, not 16; the `AGCR` entry names the Péwé and Folio material and the
        `AGSP` entry mentions Special Paper 9; the dropdown change is unaffected.
      - `About_Page_Draft.docx`: loses its `PEGC`, `GGIF` and `AGS9` entries, and
        the `AGCR` and `AGSP` entries gain a sentence. A later tracked-changes edit
        that needs the user's go-ahead.
- [ ] 6.11 Production, in one maintenance window, only after the API alias change
      (including 6.10) is live on prod and after the Notify step (5.6): read
      patch 19's preflight on `azlibrary` **before** patch 18 runs, then run 18 and
      19 back to back. **Needs a fresh explicit go-ahead from the user naming the
      exact commands; no earlier approval carries over.**
