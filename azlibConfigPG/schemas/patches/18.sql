-- 18.sql  Consolidate 12 legacy collection groups into 5.
--
-- Spec and design: openspec/changes/consolidate-collection-groups/
--
--   Arizona Geological Survey - Contributed Reports (AGCR)  <- AGCR, AGCM, AGMM
--   Arizona Geological Survey - Outreach Publications (OUTR) <- PPPP, DTES, AGSC
--   Arizona Geological Survey - Digital Maps (AGDM)          <- AGDM, AGMS
--   Arizona Geological Survey - News (NEWS)                  <- AGFN, GMAG
--   U.S. Bureau of Mines (USBM)                              <- BMIC, BMRI
--
-- No perm_id is changed. A perm_id prefix is the group abbreviation at the time
-- the collection was created and carries no meaning afterwards.
--
-- HOW IT WORKS
--   metadata.collections_trigger() resolves collections.collection_group_id from
--   json_data->'collection_group'->>'name' on every write to metadata.azgs, so
--   changing only collections.collection_group_id would be reverted by the next
--   edit. This patch rewrites the JSON and lets the trigger move the foreign key,
--   then moves any collection with no metadata.azgs row directly.
--
-- HOW TO RUN
--   Run against devazlib first. Run the PREFLIGHT block below and read it before
--   running the patch, and do not write expected figures anywhere until you have.
--   Apply with psql in autocommit mode, so that the batches commit:
--       psql -d devazlib -f 18.sql
--   Do NOT wrap it in a single transaction (psql --single-transaction, or BEGIN):
--   the batched rewrite issues COMMIT inside a DO block, which fails there.
--
--   Idempotent: a second run finds no legacy group and changes nothing.
--   Resumable: if it stops part-way, running it again carries on.
--   The closing assertions raise an exception on any violation. Batches have
--   already committed by then, so recovery is the ROLLBACK block at the foot of
--   this file, which uses the backup tables.

DO $$
BEGIN
	RAISE NOTICE 'patch 18: running against database "%"', current_database();
END
$$;

-- =============================================================================
-- PREFLIGHT (read only). Copy these out and run them before the patch.
-- =============================================================================
--
-- 1. The legacy groups, and how much they hold.
--
--   select g.collection_group_id, g.collection_group_name, g.collection_group_abbrv,
--          count(distinct c.collection_id) as collections,
--          count(a.metadata_id)            as metadata_rows
--   from public.collection_groups g
--     left join public.collections c on c.collection_group_id = g.collection_group_id
--     left join metadata.azgs a on a.collection_id = c.collection_id
--   where g.collection_group_abbrv in
--     ('AGCR','AGCM','AGMM','PPPP','DTES','AGSC','AGDM','AGMS','AGFN','GMAG','BMIC','BMRI')
--   group by 1,2,3 order by 3, 1;
--
--   Expect 12 rows (13 if a target name already exists, see query 4).
--
-- 2. Collections whose foreign key and JSON disagree about their group, before
--    anything changes. Normally empty. The patch selects rows by the foreign key
--    and rewrites the JSON name, so these are repaired as a side effect.
--
--   select c.collection_id, c.perm_id, g.collection_group_name as fk_group,
--          a.json_data->'collection_group'->>'name' as json_group
--   from public.collections c
--     join public.collection_groups g on g.collection_group_id = c.collection_group_id
--     join metadata.azgs a on a.collection_id = c.collection_id
--   where a.json_data->'collection_group'->>'name' is distinct from g.collection_group_name;
--
-- 2b. Collections that already have no group at all (a metadata name that matched
--    nothing, e.g. with a trailing space, makes the trigger store null). The patch
--    selects by the foreign key, so it does not move these; they stay null.
--
--   select c.collection_id, c.perm_id, a.json_data->'collection_group'->>'name' as json_group
--   from public.collections c
--     left join metadata.azgs a on a.collection_id = c.collection_id
--   where c.collection_group_id is null;
--
-- 3. Collections in a legacy group with no metadata.azgs row. They are moved
--    directly, not through the trigger.
--
--   select c.collection_id, c.perm_id
--   from public.collections c
--     join public.collection_groups g on g.collection_group_id = c.collection_group_id
--   where g.collection_group_abbrv in
--     ('AGCR','AGCM','AGMM','PPPP','DTES','AGSC','AGDM','AGMS','AGFN','GMAG','BMIC','BMRI')
--     and not exists (select 1 from metadata.azgs a where a.collection_id = c.collection_id);
--
-- 4. Any group that already has a target's name or a target's abbreviation.
--    "Arizona Geological Survey Digital Geologic Maps" (ADGM) is a different
--    series from Digital Maps (AGDM) and is NOT merged. Check it is listed here
--    as untouched and not mistaken for a legacy group.
--
--   select collection_group_id, collection_group_name, collection_group_abbrv
--   from public.collection_groups
--   where collection_group_name like 'Arizona Geological Survey - %'
--      or collection_group_name = 'U.S. Bureau of Mines'
--      or collection_group_abbrv in ('OUTR','NEWS','USBM','ADGM')
--   order by 3, 1;
--
-- 5. The permitted names a metadata file must now carry (for the Notify step).
--
--   select collection_group_name from public.collection_groups order by 1;
--
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. The mapping. Legacy groups are matched by abbreviation, not by name, so a
--    stray trailing space or an older spelling in production does not hide one.
--    A target is never a legacy group, even where it reuses an abbreviation.
-- -----------------------------------------------------------------------------

CREATE TEMP TABLE consolidate_targets (
	new_name   text PRIMARY KEY,
	new_abbrv  text NOT NULL,
	new_desc   text
);

INSERT INTO consolidate_targets (new_name, new_abbrv, new_desc) VALUES
	('Arizona Geological Survey - Contributed Reports', 'AGCR',
	 'Geologic reports and maps drafted by geologists not affiliated with AZGS, including the former Contributed Maps and Miscellaneous Maps series.'),
	('Arizona Geological Survey - Outreach Publications', 'OUTR',
	 'Conference posters, the Down-To-Earth booklet series, and AZGS circulars.'),
	('Arizona Geological Survey - Digital Maps', 'AGDM',
	 'Digital maps published by AZGS, including thematic environmental geology maps and the former Map Series.'),
	('Arizona Geological Survey - News', 'NEWS',
	 'Newsletters and magazines of the Arizona Geological Survey, 1971 to the present.'),
	('U.S. Bureau of Mines', 'USBM',
	 'Select Arizona-based US Bureau of Mines Investigation Circulars and Research Investigation reports.');

CREATE TEMP TABLE consolidate_map (
	old_abbrv text PRIMARY KEY,
	new_name  text NOT NULL REFERENCES consolidate_targets (new_name)
);

INSERT INTO consolidate_map (old_abbrv, new_name) VALUES
	('AGCR', 'Arizona Geological Survey - Contributed Reports'),
	('AGCM', 'Arizona Geological Survey - Contributed Reports'),
	('AGMM', 'Arizona Geological Survey - Contributed Reports'),
	('PPPP', 'Arizona Geological Survey - Outreach Publications'),
	('DTES', 'Arizona Geological Survey - Outreach Publications'),
	('AGSC', 'Arizona Geological Survey - Outreach Publications'),
	('AGDM', 'Arizona Geological Survey - Digital Maps'),
	('AGMS', 'Arizona Geological Survey - Digital Maps'),
	('AGFN', 'Arizona Geological Survey - News'),
	('GMAG', 'Arizona Geological Survey - News'),
	('BMIC', 'U.S. Bureau of Mines'),
	('BMRI', 'U.S. Bureau of Mines');

-- The groups to retire, as they stand now.
CREATE TEMP TABLE consolidate_legacy AS
	SELECT g.collection_group_id,
	       g.collection_group_name,
	       g.collection_group_abbrv,
	       m.new_name
	FROM public.collection_groups g
		JOIN consolidate_map m ON m.old_abbrv = g.collection_group_abbrv
	WHERE g.collection_group_name NOT IN (SELECT new_name FROM consolidate_targets);

-- Snapshots the closing assertions compare against.
CREATE TEMP TABLE consolidate_before_collections AS
	SELECT collection_id, perm_id, collection_group_id FROM public.collections;

CREATE TEMP TABLE consolidate_before_other_groups AS
	SELECT collection_group_id, collection_group_name
	FROM public.collection_groups
	WHERE collection_group_id NOT IN (SELECT collection_group_id FROM consolidate_legacy)
	  AND collection_group_name NOT IN (SELECT new_name FROM consolidate_targets);

DO $$
DECLARE
	n_legacy integer;
BEGIN
	SELECT count(*) INTO n_legacy FROM consolidate_legacy;
	RAISE NOTICE 'patch 18: % legacy group(s) to consolidate', n_legacy;
END
$$;

-- -----------------------------------------------------------------------------
-- 2. Backups. Written once and preserved across re-runs. Deleting a group is the
--    one step that cannot be undone from the data alone.
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.collection_groups_backup_consolidate (
	collection_group_id    integer PRIMARY KEY,
	collection_group_name  text,
	collection_group_desc  text,
	collection_group_abbrv text,
	backed_up_at           timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.collection_groups_backup_consolidate
	(collection_group_id, collection_group_name, collection_group_desc, collection_group_abbrv)
SELECT g.collection_group_id, g.collection_group_name, g.collection_group_desc, g.collection_group_abbrv
FROM public.collection_groups g
	JOIN consolidate_legacy l ON l.collection_group_id = g.collection_group_id
WHERE NOT EXISTS (
	SELECT 1 FROM public.collection_groups_backup_consolidate b
	WHERE b.collection_group_id = g.collection_group_id
);

-- One row per collection in a legacy group: its old group id, and the old
-- collection_group object from the metadata where there is a metadata row.
CREATE TABLE IF NOT EXISTS metadata.azgs_backup_consolidate (
	collection_id           integer PRIMARY KEY,
	old_collection_group_id integer NOT NULL,
	collection_group        jsonb,
	backed_up_at            timestamptz NOT NULL DEFAULT now()
);

INSERT INTO metadata.azgs_backup_consolidate (collection_id, old_collection_group_id, collection_group)
SELECT c.collection_id, c.collection_group_id, a.json_data->'collection_group'
FROM public.collections c
	JOIN consolidate_legacy l ON l.collection_group_id = c.collection_group_id
	LEFT JOIN LATERAL (
		SELECT json_data FROM metadata.azgs x
		WHERE x.collection_id = c.collection_id
		ORDER BY x.metadata_id LIMIT 1
	) a ON true
WHERE NOT EXISTS (
	SELECT 1 FROM metadata.azgs_backup_consolidate b WHERE b.collection_id = c.collection_id
);

-- -----------------------------------------------------------------------------
-- 3. The target groups must exist BEFORE the JSON is rewritten: the trigger
--    resolves the name, and a name that matches nothing silently assigns null.
-- -----------------------------------------------------------------------------

INSERT INTO public.collection_groups (collection_group_name, collection_group_desc, collection_group_abbrv)
SELECT new_name, new_desc, new_abbrv FROM consolidate_targets
ON CONFLICT (collection_group_name) DO NOTHING;

-- -----------------------------------------------------------------------------
-- 4. Rewrite the group in the metadata JSON, in committed batches by metadata_id.
--    Each row fires six BEFORE triggers that rebuild geom and tsvector columns,
--    so one statement over every row would hold locks for a long time. The
--    collections_trigger moves collections.collection_group_id as each row is
--    written. collection_group.id is updated only where the key is present.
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
		JOIN consolidate_legacy l ON l.collection_group_id = c.collection_group_id;

	IF lo IS NULL THEN
		RAISE NOTICE 'patch 18: no metadata rows in a legacy group, nothing to rewrite';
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
			JOIN consolidate_legacy l ON l.collection_group_id = c.collection_group_id
			JOIN public.collection_groups ng ON ng.collection_group_name = l.new_name
		 WHERE a.collection_id = c.collection_id
		   AND a.metadata_id >= lo AND a.metadata_id < hi;

		GET DIAGNOSTICS n = ROW_COUNT;
		changed := changed + n;

		COMMIT;

		IF (lo / step) % 20 = 0 THEN
			RAISE NOTICE 'patch 18: metadata_id < % : % rows rewritten so far, elapsed %',
				hi, changed, clock_timestamp() - t0;
		END IF;

		lo := hi;
	END LOOP;

	RAISE NOTICE 'patch 18: % metadata rows rewritten, elapsed %', changed, clock_timestamp() - t0;
END
$batch$;

-- -----------------------------------------------------------------------------
-- 5. Collections the trigger did not reach: those with no metadata.azgs row.
-- -----------------------------------------------------------------------------

DO $$
DECLARE
	n bigint;
BEGIN
	UPDATE public.collections c
	   SET collection_group_id = ng.collection_group_id
	  FROM consolidate_legacy l
		JOIN public.collection_groups ng ON ng.collection_group_name = l.new_name
	 WHERE c.collection_group_id = l.collection_group_id;

	GET DIAGNOSTICS n = ROW_COUNT;
	RAISE NOTICE 'patch 18: % collection(s) moved directly (no metadata row)', n;
END
$$;

-- -----------------------------------------------------------------------------
-- 6. Retire the legacy groups. Refuses if any collection still references one.
-- -----------------------------------------------------------------------------

DO $$
DECLARE
	still bigint;
	gone  bigint;
BEGIN
	SELECT count(*) INTO still
	  FROM public.collections c
		JOIN consolidate_legacy l ON l.collection_group_id = c.collection_group_id;

	IF still > 0 THEN
		RAISE EXCEPTION 'patch 18: % collection(s) still reference a legacy group, refusing to delete it', still;
	END IF;

	DELETE FROM public.collection_groups g
	 USING consolidate_legacy l
	 WHERE g.collection_group_id = l.collection_group_id;

	GET DIAGNOSTICS gone = ROW_COUNT;
	RAISE NOTICE 'patch 18: % legacy group(s) deleted', gone;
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
		JOIN consolidate_before_collections b ON b.collection_id = c.collection_id
	 WHERE c.collection_group_id IS NULL AND b.collection_group_id IS NOT NULL;
	IF n > 0 THEN fails := fails || format('%s collection(s) lost their group', n); END IF;

	SELECT count(*) INTO n
	  FROM public.collection_groups g
		JOIN consolidate_map m ON m.old_abbrv = g.collection_group_abbrv
	 WHERE g.collection_group_name NOT IN (SELECT new_name FROM consolidate_targets);
	IF n > 0 THEN fails := fails || format('%s legacy group(s) still exist', n); END IF;

	SELECT count(*) INTO n
	  FROM consolidate_targets t
	 WHERE NOT EXISTS (SELECT 1 FROM public.collection_groups g WHERE g.collection_group_name = t.new_name);
	IF n > 0 THEN fails := fails || format('%s target group(s) missing', n); END IF;

	SELECT count(*) INTO n
	  FROM public.collections c
		JOIN public.collection_groups g ON g.collection_group_id = c.collection_group_id
		JOIN metadata.azgs a ON a.collection_id = c.collection_id
	 WHERE a.json_data->'collection_group'->>'name' IS DISTINCT FROM g.collection_group_name;
	IF n > 0 THEN fails := fails || format('%s metadata row(s) disagree with their collection''s group', n); END IF;

	SELECT count(*) INTO n
	  FROM consolidate_before_collections b
		FULL JOIN public.collections c ON c.collection_id = b.collection_id
	 WHERE b.perm_id IS DISTINCT FROM c.perm_id;
	IF n > 0 THEN fails := fails || format('%s collection(s) added, lost or had their perm_id changed', n); END IF;

	SELECT count(*) INTO n
	  FROM public.lineage l
	 WHERE NOT EXISTS (SELECT 1 FROM public.collections c WHERE c.perm_id = l.collection)
	    OR NOT EXISTS (SELECT 1 FROM public.collections c WHERE c.perm_id = l.supersedes);
	IF n > 0 THEN fails := fails || format('%s lineage row(s) no longer resolve', n); END IF;

	SELECT count(*) INTO n
	  FROM consolidate_before_other_groups o
	 WHERE NOT EXISTS (
		SELECT 1 FROM public.collection_groups g
		WHERE g.collection_group_id = o.collection_group_id
		  AND g.collection_group_name = o.collection_group_name
	 );
	IF n > 0 THEN fails := fails || format('%s group(s) outside the mapping were changed or removed', n); END IF;

	IF array_length(fails, 1) > 0 THEN
		RAISE EXCEPTION 'patch 18 FAILED assertions: %', array_to_string(fails, '; ');
	END IF;

	RAISE NOTICE 'patch 18: all assertions passed';
END
$$;

-- =============================================================================
-- ROLLBACK (manual; commented). Needs the two backup tables. Run only if the
-- patch was applied and must be undone. It restores the legacy groups with their
-- original ids, puts the old collection_group object back in each metadata row
-- (the trigger then moves the foreign key back by name), moves collections with
-- no metadata row directly, and removes the target groups once they are empty.
-- The target groups are only deleted if nothing references them.
--
--   INSERT INTO public.collection_groups
--     (collection_group_id, collection_group_name, collection_group_desc, collection_group_abbrv)
--   SELECT collection_group_id, collection_group_name, collection_group_desc, collection_group_abbrv
--   FROM public.collection_groups_backup_consolidate
--   ON CONFLICT (collection_group_id) DO NOTHING;
--
--   UPDATE metadata.azgs a
--      SET json_data = jsonb_set(a.json_data, '{collection_group}', b.collection_group, true)
--     FROM metadata.azgs_backup_consolidate b
--    WHERE a.collection_id = b.collection_id AND b.collection_group IS NOT NULL;
--
--   UPDATE public.collections c
--      SET collection_group_id = b.old_collection_group_id
--     FROM metadata.azgs_backup_consolidate b
--    WHERE c.collection_id = b.collection_id
--      AND c.collection_group_id <> b.old_collection_group_id;
--
--   DELETE FROM public.collection_groups g
--    WHERE g.collection_group_name IN (
--      'Arizona Geological Survey - Contributed Reports',
--      'Arizona Geological Survey - Outreach Publications',
--      'Arizona Geological Survey - Digital Maps',
--      'Arizona Geological Survey - News',
--      'U.S. Bureau of Mines')
--      AND NOT EXISTS (SELECT 1 FROM public.collections c
--                      WHERE c.collection_group_id = g.collection_group_id);
--
--   -- Then reset the serial so new groups do not collide with restored ids:
--   SELECT setval(pg_get_serial_sequence('public.collection_groups','collection_group_id'),
--                 (SELECT max(collection_group_id) FROM public.collection_groups));
-- =============================================================================
