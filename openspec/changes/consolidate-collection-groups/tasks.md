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

- [ ] 5.1 **Companion change in `azlibrary_api`:** alias the 12 retired
      abbreviations to their new groups in the metadata search path
      (`verifyCollectionGroups()` and the `collection_group` filter, include and
      `!` exclusion), so old links and scripts return results instead of a 400.
      Ingest keeps rejecting retired names. Propose it there; do not edit that
      repository from this change.
- [ ] 5.2 **Gate production on 5.1.** Deploy order is API alias, then patch 18,
      then any React change. Add this to the production step so the patch is not
      run first.
- [ ] 5.3 On dev, request `/metadata?collection_group=PPPP` and confirm it
      returns the Outreach group's results once 5.1 is in, and that today
      (without it) it returns the 400. Record both.
- [ ] 5.4 Run the production patch at a quiet time and expect searches on
      `AGCR` and `AGDM` to possibly error for about 30 seconds while the old and
      new rows coexist. Confirm that on dev if it can be observed.
- [ ] 5.5 **Optional, `azlibrary_react`:** sort the dropdown by name rather than
      abbreviation, since abbreviations now carry less meaning. No change is
      required for the new groups to appear.
- [ ] 5.6 Notify, before production: the ten retired abbreviations and where
      each goes; that `AGCR` and `AGDM` now mean the merged set; that CSV, RIS
      and EndNote exports carry the new group names; and that new `perm_id`s in
      merged groups use `OUTR`, `NEWS` or `USBM` prefixes while existing ones are
      unchanged.
