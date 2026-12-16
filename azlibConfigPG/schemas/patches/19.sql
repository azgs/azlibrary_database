-- 19.sql  Merge 3 more collection groups into 2 that already exist.
--
-- Spec and design: openspec/changes/consolidate-collection-groups/ (D7 to D10)
--
--   Arizona Geological Survey - Contributed Reports (AGCR) <- PEGC, GGIF
--   Arizona Geological Survey Special Paper (AGSP)         <- AGS9
--
-- ASSUMES PATCH 18 HAS RUN. AGCR (by name) is created by patch 18. The patch
-- stops, before it changes anything, if either target or the Digital Maps group
-- (whose description it also edits) is missing. It inserts no groups.
--
-- No perm_id is changed. A perm_id prefix is the group abbreviation at the time
-- the collection was created and carries no meaning afterwards.
--
-- Besides moving collections it sets two descriptions (the text is below):
--   AGCR  now names the Pewe folios and the Geologic Investigation Folio
--   AGDM  drops "thematic environmental geology maps", which leaves for AGCR
-- The AGSP description is NOT touched (it is being settled offline).
--
-- HOW IT WORKS
--   Same engine as patch 18. metadata.collections_trigger() resolves
--   collections.collection_group_id from json_data->'collection_group'->>'name'
--   on every write to metadata.azgs, so this patch rewrites the JSON and lets the
--   trigger move the foreign key, then moves any collection with no
--   metadata.azgs row directly.
--
--   It has its OWN backup tables (suffix _consolidate19). Patch 18's ROLLBACK
--   restores everything in its *_backup_consolidate tables, so sharing them
--   would make a rollback of one patch undo the other.
--
-- HOW TO RUN
--   Run against devazlib first. Run the PREFLIGHT block below and read it before
--   running the patch; the figures in the openspec change are as read on
--   2026-12-16 and must be re-read. Apply with psql in autocommit mode, so that
--   the batches commit:
--       psql -d devazlib -f 19.sql
--   Do NOT wrap it in a single transaction (psql --single-transaction, or BEGIN):
--   the batched rewrite issues COMMIT inside a DO block, which fails there.
--   The client encoding must be UTF8 or the accented text below is garbled; it is
--   written as escapes (é) so the file itself is plain ASCII.
--
--   On production run patch 18, then this patch, in one maintenance window.
--
--   Idempotent: a second run finds no legacy group and changes nothing.
--   Resumable: if it stops part-way, running it again carries on.
--   The closing assertions raise an exception on any violation. Batches have
--   already committed by then, so recovery is the ROLLBACK block at the foot of
--   this file, which uses the backup tables.

\set ON_ERROR_STOP on

DO $$
BEGIN
	RAISE NOTICE 'patch 19: running against database "%"', current_database();
END
$$;

-- =============================================================================
-- PREFLIGHT (read only). Copy these out and run them before the patch.
-- =============================================================================
--
-- 1. The groups to retire, and how much they hold.
--
--   select g.collection_group_id, g.collection_group_name, g.collection_group_abbrv,
--          count(distinct c.collection_id) as collections,
--          count(a.metadata_id)            as metadata_rows,
--          count(distinct c.collection_id) filter
--            (where not c.private and not c.removed and c.superseded_by is null) as public_current
--   from public.collection_groups g
--     left join public.collections c on c.collection_group_id = g.collection_group_id
--     left join metadata.azgs a on a.collection_id = c.collection_id
--   where g.collection_group_abbrv in ('PEGC','GGIF','AGS9')
--   group by 1,2,3 order by 3, 1;
--
--   Expect 3 rows. (Read on the dev copy of prod, 2026-12-16: PEGC 3, GGIF 3,
--   AGS9 10 of which 7 public; re-read here.)
--
-- 2. The targets, as they stand. Expect exactly 2 rows plus the Digital Maps row
--    in query 2b; if AGCR is missing, patch 18 has not run.
--
--   select g.collection_group_id, g.collection_group_name, g.collection_group_abbrv,
--          g.collection_group_desc, count(c.collection_id) as collections
--   from public.collection_groups g
--     left join public.collections c on c.collection_group_id = g.collection_group_id
--   where g.collection_group_name in
--     ('Arizona Geological Survey - Contributed Reports',
--      'Arizona Geological Survey Special Paper',
--      'Arizona Geological Survey - Digital Maps')
--   group by 1,2,3,4 order by 3;
--
-- 3. Collections whose foreign key and JSON disagree about their group, before
--    anything changes. Normally empty. The stored name of GGIF is
--    'Geologic Investiation Folio' (sic); a metadata file spelling it correctly
--    would show up here. The patch selects rows by the foreign key and rewrites
--    the JSON name, so these are repaired as a side effect.
--
--   select c.collection_id, c.perm_id, g.collection_group_name as fk_group,
--          a.json_data->'collection_group'->>'name' as json_group
--   from public.collections c
--     join public.collection_groups g on g.collection_group_id = c.collection_group_id
--     join metadata.azgs a on a.collection_id = c.collection_id
--   where a.json_data->'collection_group'->>'name' is distinct from g.collection_group_name;
--
-- 3b. Collections that already have no group at all (a metadata name that matched
--    nothing makes the trigger store null). The patch selects by the foreign
--    key, so it does not move these; they stay null.
--
--   select c.collection_id, c.perm_id, a.json_data->'collection_group'->>'name' as json_group
--   from public.collections c
--     left join metadata.azgs a on a.collection_id = c.collection_id
--   where c.collection_group_id is null;
--
-- 4. Collections in a group to retire with no metadata.azgs row. They are moved
--    directly, not through the trigger.
--
--   select c.collection_id, c.perm_id
--   from public.collections c
--     join public.collection_groups g on g.collection_group_id = c.collection_group_id
--   where g.collection_group_abbrv in ('PEGC','GGIF','AGS9')
--     and not exists (select 1 from metadata.azgs a where a.collection_id = c.collection_id);
--
-- 5. Groups the patch must NOT touch, shown for the reader: SSGD, ADMM, OGPB,
--    ADGM (Digital Geologic Maps, a different series from Digital Maps).
--
--   select collection_group_id, collection_group_name, collection_group_abbrv
--   from public.collection_groups
--   where collection_group_abbrv in ('SSGD','ADMM','OGPB','ADGM') order by 3;
--
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. The mapping. Retired groups are matched by abbreviation, not by name, so a
--    stray trailing space or an older spelling in production does not hide one.
--    A target is looked up by NAME and is never itself retired.
-- -----------------------------------------------------------------------------

CREATE TEMP TABLE consolidate19_targets (
	new_name text PRIMARY KEY
);

INSERT INTO consolidate19_targets (new_name) VALUES
	('Arizona Geological Survey - Contributed Reports'),
	('Arizona Geological Survey Special Paper');

CREATE TEMP TABLE consolidate19_map (
	old_abbrv text PRIMARY KEY,
	new_name  text NOT NULL REFERENCES consolidate19_targets (new_name)
);

INSERT INTO consolidate19_map (old_abbrv, new_name) VALUES
	('PEGC', 'Arizona Geological Survey - Contributed Reports'),
	('GGIF', 'Arizona Geological Survey - Contributed Reports'),
	('AGS9', 'Arizona Geological Survey Special Paper');

-- Descriptions this patch sets, by group name. AGSP is deliberately absent.
CREATE TEMP TABLE consolidate19_descs (
	group_name text PRIMARY KEY,
	new_desc   text NOT NULL
);

INSERT INTO consolidate19_descs (group_name, new_desc) VALUES
	('Arizona Geological Survey - Contributed Reports',
	 E'Geologic reports and maps drafted by geologists not affiliated with AZGS, including the former Contributed Maps and Miscellaneous Maps series, the Troy L. Péwé environmental geology folios and the Geologic Investigation Folio.'),
	('Arizona Geological Survey - Digital Maps',
	 'Digital maps published by AZGS, including the former Map Series.');

-- Stop, before anything changes, if patch 18 has not run.
DO $$
DECLARE
	missing text;
BEGIN
	SELECT string_agg(n, '; ' ORDER BY n) INTO missing
	  FROM (
		SELECT new_name AS n FROM consolidate19_targets
		UNION
		SELECT group_name FROM consolidate19_descs
	  ) x
	 WHERE NOT EXISTS (SELECT 1 FROM public.collection_groups g WHERE g.collection_group_name = x.n);

	IF missing IS NOT NULL THEN
		RAISE EXCEPTION 'patch 19: group(s) not found by name: %. Has patch 18 been run? Nothing was changed.', missing;
	END IF;
END
$$;

-- The groups to retire, as they stand now.
CREATE TEMP TABLE consolidate19_legacy AS
	SELECT g.collection_group_id,
	       g.collection_group_name,
	       g.collection_group_abbrv,
	       m.new_name
	FROM public.collection_groups g
		JOIN consolidate19_map m ON m.old_abbrv = g.collection_group_abbrv
	WHERE g.collection_group_name NOT IN (SELECT new_name FROM consolidate19_targets);

-- Snapshots the closing assertions compare against.
CREATE TEMP TABLE consolidate19_before_collections AS
	SELECT collection_id, perm_id, collection_group_id FROM public.collections;

-- Every group that is not retired. Name and abbreviation must survive; the
-- description must too, except where this patch sets it.
CREATE TEMP TABLE consolidate19_before_other_groups AS
	SELECT collection_group_id, collection_group_name, collection_group_abbrv, collection_group_desc
	FROM public.collection_groups
	WHERE collection_group_id NOT IN (SELECT collection_group_id FROM consolidate19_legacy);

-- How many collections each target holds now, and how many it is about to gain.
CREATE TEMP TABLE consolidate19_expect AS
	SELECT t.new_name,
	       g.collection_group_id,
	       (SELECT count(*) FROM public.collections c
	         WHERE c.collection_group_id = g.collection_group_id) AS before_n,
	       (SELECT count(*) FROM public.collections c
	          JOIN consolidate19_legacy l ON l.collection_group_id = c.collection_group_id
	         WHERE l.new_name = t.new_name) AS moving_n
	FROM consolidate19_targets t
		JOIN public.collection_groups g ON g.collection_group_name = t.new_name;

DO $$
DECLARE
	n_legacy integer;
	r record;
BEGIN
	SELECT count(*) INTO n_legacy FROM consolidate19_legacy;
	RAISE NOTICE 'patch 19: % group(s) to retire', n_legacy;
	FOR r IN SELECT * FROM consolidate19_expect ORDER BY new_name LOOP
		RAISE NOTICE 'patch 19: "%" holds % collection(s) and gains %', r.new_name, r.before_n, r.moving_n;
	END LOOP;
END
$$;

-- -----------------------------------------------------------------------------
-- 2. Backups. Written once and preserved across re-runs. Deleting a group is the
--    one step that cannot be undone from the data alone.
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.collection_groups_backup_consolidate19 (
	collection_group_id    integer PRIMARY KEY,
	collection_group_name  text,
	collection_group_desc  text,
	collection_group_abbrv text,
	backed_up_at           timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.collection_groups_backup_consolidate19
	(collection_group_id, collection_group_name, collection_group_desc, collection_group_abbrv)
SELECT g.collection_group_id, g.collection_group_name, g.collection_group_desc, g.collection_group_abbrv
FROM public.collection_groups g
	JOIN consolidate19_legacy l ON l.collection_group_id = g.collection_group_id
WHERE NOT EXISTS (
	SELECT 1 FROM public.collection_groups_backup_consolidate19 b
	WHERE b.collection_group_id = g.collection_group_id
);

-- The description of each group this patch edits, as it was before.
CREATE TABLE IF NOT EXISTS public.collection_group_desc_backup_consolidate19 (
	collection_group_id   integer PRIMARY KEY,
	collection_group_name text,
	old_desc              text,
	backed_up_at          timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.collection_group_desc_backup_consolidate19
	(collection_group_id, collection_group_name, old_desc)
SELECT g.collection_group_id, g.collection_group_name, g.collection_group_desc
FROM public.collection_groups g
	JOIN consolidate19_descs d ON d.group_name = g.collection_group_name
WHERE NOT EXISTS (
	SELECT 1 FROM public.collection_group_desc_backup_consolidate19 b
	WHERE b.collection_group_id = g.collection_group_id
);

-- One row per collection in a retired group: its old group id, and the old
-- collection_group object from the metadata where there is a metadata row.
CREATE TABLE IF NOT EXISTS metadata.azgs_backup_consolidate19 (
	collection_id           integer PRIMARY KEY,
	old_collection_group_id integer NOT NULL,
	collection_group        jsonb,
	backed_up_at            timestamptz NOT NULL DEFAULT now()
);

INSERT INTO metadata.azgs_backup_consolidate19 (collection_id, old_collection_group_id, collection_group)
SELECT c.collection_id, c.collection_group_id, a.json_data->'collection_group'
FROM public.collections c
	JOIN consolidate19_legacy l ON l.collection_group_id = c.collection_group_id
	LEFT JOIN LATERAL (
		SELECT json_data FROM metadata.azgs x
		WHERE x.collection_id = c.collection_id
		ORDER BY x.metadata_id LIMIT 1
	) a ON true
WHERE NOT EXISTS (
	SELECT 1 FROM metadata.azgs_backup_consolidate19 b WHERE b.collection_id = c.collection_id
);

-- -----------------------------------------------------------------------------
-- 3. Rewrite the group in the metadata JSON, in committed batches by metadata_id.
--    Each row fires six BEFORE triggers that rebuild geom and tsvector columns,
--    so one statement over every row would hold locks for a long time. The
--    collections_trigger moves collections.collection_group_id as each row is
--    written. collection_group.id is updated only where the key is present.
--    (The targets already exist, so unlike patch 18 nothing is inserted first.)
-- -----------------------------------------------------------------------------

DO $batch$
DECLARE
	step    integer := 500;
	lo      integer;
	hi      integer;
	max_id  integer;
	n       integer;
	changed bigint := 0;
	t0      timestamptz := clock_timestamp();
BEGIN
	SELECT min(a.metadata_id), max(a.metadata_id) + 1
	  INTO lo, max_id
	  FROM metadata.azgs a
		JOIN public.collections c ON c.collection_id = a.collection_id
		JOIN consolidate19_legacy l ON l.collection_group_id = c.collection_group_id;

	IF lo IS NULL THEN
		RAISE NOTICE 'patch 19: no metadata rows in a retired group, nothing to rewrite';
		RETURN;
	END IF;

	WHILE lo < max_id LOOP
		hi := lo + step;

		UPDATE metadata.azgs a
		   SET json_data = jsonb_set(
				a.json_data,
				'{collection_group}',
				CASE WHEN jsonb_typeof(a.json_data->'collection_group') = 'object'
				     THEN a.json_data->'collection_group'
				     ELSE '{}'::jsonb
				END
				|| jsonb_build_object('name', ng.collection_group_name)
				|| CASE WHEN jsonb_typeof(a.json_data->'collection_group') = 'object'
				         AND (a.json_data->'collection_group') ? 'id'
				        THEN jsonb_build_object('id', ng.collection_group_id)
				        ELSE '{}'::jsonb
				END,
				true)
		  FROM public.collections c
			JOIN consolidate19_legacy l ON l.collection_group_id = c.collection_group_id
			JOIN public.collection_groups ng ON ng.collection_group_name = l.new_name
		 WHERE a.collection_id = c.collection_id
		   AND a.metadata_id >= lo AND a.metadata_id < hi;

		GET DIAGNOSTICS n = ROW_COUNT;
		changed := changed + n;

		COMMIT;

		lo := hi;
	END LOOP;

	RAISE NOTICE 'patch 19: % metadata rows rewritten, elapsed %', changed, clock_timestamp() - t0;
END
$batch$;

-- -----------------------------------------------------------------------------
-- 4. Collections the trigger did not reach: those with no metadata.azgs row.
-- -----------------------------------------------------------------------------

DO $$
DECLARE
	n bigint;
BEGIN
	UPDATE public.collections c
	   SET collection_group_id = ng.collection_group_id
	  FROM consolidate19_legacy l
		JOIN public.collection_groups ng ON ng.collection_group_name = l.new_name
	 WHERE c.collection_group_id = l.collection_group_id;

	GET DIAGNOSTICS n = ROW_COUNT;
	RAISE NOTICE 'patch 19: % collection(s) moved directly (no metadata row)', n;
END
$$;

-- -----------------------------------------------------------------------------
-- 5. Retire the groups. Refuses if any collection still references one.
-- -----------------------------------------------------------------------------

DO $$
DECLARE
	still bigint;
	gone  bigint;
BEGIN
	SELECT count(*) INTO still
	  FROM public.collections c
		JOIN consolidate19_legacy l ON l.collection_group_id = c.collection_group_id;

	IF still > 0 THEN
		RAISE EXCEPTION 'patch 19: % collection(s) still reference a retired group, refusing to delete it', still;
	END IF;

	DELETE FROM public.collection_groups g
	 USING consolidate19_legacy l
	 WHERE g.collection_group_id = l.collection_group_id;

	GET DIAGNOSTICS gone = ROW_COUNT;
	RAISE NOTICE 'patch 19: % group(s) deleted', gone;
END
$$;

-- -----------------------------------------------------------------------------
-- 6. Descriptions. Idempotent: only a row that differs is written. The old text
--    is already in the backup table (step 2).
-- -----------------------------------------------------------------------------

DO $$
DECLARE
	n bigint;
BEGIN
	UPDATE public.collection_groups g
	   SET collection_group_desc = d.new_desc
	  FROM consolidate19_descs d
	 WHERE g.collection_group_name = d.group_name
	   AND g.collection_group_desc IS DISTINCT FROM d.new_desc;

	GET DIAGNOSTICS n = ROW_COUNT;
	RAISE NOTICE 'patch 19: % description(s) updated', n;
END
$$;

-- -----------------------------------------------------------------------------
-- 7. Closing assertions. Raises, listing every failure, if any is violated.
-- -----------------------------------------------------------------------------

DO $$
DECLARE
	fails text[] := '{}';
	n bigint;
BEGIN
	-- Collections that had no group before are reported by the preflight and are
	-- not this patch's concern; what must not happen is a new one.
	SELECT count(*) INTO n
	  FROM public.collections c
		JOIN consolidate19_before_collections b ON b.collection_id = c.collection_id
	 WHERE c.collection_group_id IS NULL AND b.collection_group_id IS NOT NULL;
	IF n > 0 THEN fails := fails || format('%s collection(s) lost their group', n); END IF;

	SELECT count(*) INTO n
	  FROM public.collection_groups g
		JOIN consolidate19_map m ON m.old_abbrv = g.collection_group_abbrv
	 WHERE g.collection_group_name NOT IN (SELECT new_name FROM consolidate19_targets);
	IF n > 0 THEN fails := fails || format('%s retired group(s) still exist', n); END IF;

	-- Each target grew by exactly the number of collections that moved into it.
	SELECT count(*) INTO n
	  FROM consolidate19_expect e
	 WHERE (SELECT count(*) FROM public.collections c
	         WHERE c.collection_group_id = e.collection_group_id) <> e.before_n + e.moving_n;
	IF n > 0 THEN fails := fails || format('%s target group(s) did not grow by exactly the number moved', n); END IF;

	SELECT count(*) INTO n
	  FROM public.collections c
		JOIN public.collection_groups g ON g.collection_group_id = c.collection_group_id
		JOIN metadata.azgs a ON a.collection_id = c.collection_id
	 WHERE a.json_data->'collection_group'->>'name' IS DISTINCT FROM g.collection_group_name;
	IF n > 0 THEN fails := fails || format('%s metadata row(s) disagree with their collection''s group', n); END IF;

	SELECT count(*) INTO n
	  FROM consolidate19_before_collections b
		FULL JOIN public.collections c ON c.collection_id = b.collection_id
	 WHERE b.perm_id IS DISTINCT FROM c.perm_id;
	IF n > 0 THEN fails := fails || format('%s collection(s) added, lost or had their perm_id changed', n); END IF;

	SELECT count(*) INTO n
	  FROM public.lineage l
	 WHERE NOT EXISTS (SELECT 1 FROM public.collections c WHERE c.perm_id = l.collection)
	    OR NOT EXISTS (SELECT 1 FROM public.collections c WHERE c.perm_id = l.supersedes);
	IF n > 0 THEN fails := fails || format('%s lineage row(s) no longer resolve', n); END IF;

	-- Every group that was not retired still has its id, name and abbreviation,
	-- and its description unless this patch set it. This covers the groups patch
	-- 18 created, AGSP (description untouched), SSGD, ADMM, OGPB and ADGM.
	SELECT count(*) INTO n
	  FROM consolidate19_before_other_groups o
	 WHERE NOT EXISTS (
		SELECT 1 FROM public.collection_groups g
		WHERE g.collection_group_id = o.collection_group_id
		  AND g.collection_group_name = o.collection_group_name
		  AND g.collection_group_abbrv IS NOT DISTINCT FROM o.collection_group_abbrv
		  AND (g.collection_group_desc IS NOT DISTINCT FROM o.collection_group_desc
		       OR o.collection_group_name IN (SELECT group_name FROM consolidate19_descs))
	 );
	IF n > 0 THEN fails := fails || format('%s group(s) outside the mapping were changed or removed', n); END IF;

	SELECT count(*) INTO n
	  FROM consolidate19_descs d
		JOIN public.collection_groups g ON g.collection_group_name = d.group_name
	 WHERE g.collection_group_desc IS DISTINCT FROM d.new_desc;
	IF n > 0 THEN fails := fails || format('%s description(s) not set', n); END IF;

	IF array_length(fails, 1) > 0 THEN
		RAISE EXCEPTION 'patch 19 FAILED assertions: %', array_to_string(fails, '; ');
	END IF;

	RAISE NOTICE 'patch 19: all assertions passed';
END
$$;

-- =============================================================================
-- ROLLBACK (manual; commented). Needs the three *_backup_consolidate19 tables.
-- Run only if the patch was applied and must be undone. It restores the retired
-- groups with their original ids, puts the old collection_group object back in
-- each metadata row (the trigger then moves the foreign key back by name), moves
-- collections with no metadata row directly, and restores the two descriptions.
-- The target groups are NOT deleted: they existed before this patch.
-- It does not touch patch 18's backup tables, and patch 18's rollback does not
-- touch these.
--
--   INSERT INTO public.collection_groups
--     (collection_group_id, collection_group_name, collection_group_desc, collection_group_abbrv)
--   SELECT collection_group_id, collection_group_name, collection_group_desc, collection_group_abbrv
--   FROM public.collection_groups_backup_consolidate19
--   ON CONFLICT (collection_group_id) DO NOTHING;
--
--   UPDATE metadata.azgs a
--      SET json_data = jsonb_set(a.json_data, '{collection_group}', b.collection_group, true)
--     FROM metadata.azgs_backup_consolidate19 b
--    WHERE a.collection_id = b.collection_id AND b.collection_group IS NOT NULL;
--
--   UPDATE public.collections c
--      SET collection_group_id = b.old_collection_group_id
--     FROM metadata.azgs_backup_consolidate19 b
--    WHERE c.collection_id = b.collection_id
--      AND c.collection_group_id <> b.old_collection_group_id;
--
--   UPDATE public.collection_groups g
--      SET collection_group_desc = b.old_desc
--     FROM public.collection_group_desc_backup_consolidate19 b
--    WHERE g.collection_group_id = b.collection_group_id;
-- =============================================================================
