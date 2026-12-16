## ADDED Requirements

### Requirement: A collection's group SHALL be determined by its metadata record

The `collection_group.name` in a collection's `metadata.azgs.json_data` SHALL
name a row of `public.collection_groups`, and `collections.collection_group_id`
SHALL reference that row. The two SHALL agree for every collection.

#### Scenario: Group changed in the metadata record
- **WHEN** `collection_group.name` of a record is changed to the name of another group
- **THEN** `collections.collection_group_id` for that collection references the other group

#### Scenario: Group name matches no group
- **WHEN** a record names a group that does not exist in `public.collection_groups`
- **THEN** the write does not leave the collection associated with a different group

### Requirement: Collections SHALL be grouped under the consolidated groups

The collections formerly in the legacy series groups SHALL belong to the
consolidated group that replaces them, and the legacy groups SHALL no longer
exist.

#### Scenario: Contributed series merged
- **WHEN** the consolidation has completed
- **THEN** every collection formerly in Contributed Reports, Contributed Maps or Miscellaneous Maps belongs to "Arizona Geological Survey - Contributed Reports"

#### Scenario: Outreach series merged
- **WHEN** the consolidation has completed
- **THEN** every collection formerly in Poster Publications, Down-To-Earth Series or Circulars belongs to "Arizona Geological Survey - Outreach Publications"

#### Scenario: Digital map series merged
- **WHEN** the consolidation has completed
- **THEN** every collection formerly in Digital Maps or Map Series belongs to "Arizona Geological Survey - Digital Maps"

#### Scenario: News series merged
- **WHEN** the consolidation has completed
- **THEN** every collection formerly in Fieldnotes Newsletters or Arizona Geology Magazine belongs to "Arizona Geological Survey - News"

#### Scenario: Bureau of Mines series merged
- **WHEN** the consolidation has completed
- **THEN** every collection formerly in U.S. Bureau of Mines (I.C.) or (R.I.) belongs to "U.S. Bureau of Mines"

#### Scenario: Externally authored folios merged
- **WHEN** the consolidation has completed
- **THEN** every collection formerly in Troy L. Péwé Environmental Geology Collection or Geologic Investiation Folio belongs to "Arizona Geological Survey - Contributed Reports"

#### Scenario: Special Paper 9 merged into Special Papers
- **WHEN** the consolidation has completed
- **THEN** every collection formerly in Arizona Geological Survey Special Paper 9 belongs to "Arizona Geological Survey Special Paper"

#### Scenario: No collection is lost or ungrouped
- **WHEN** the consolidation has completed
- **THEN** the number of collections is unchanged
- **AND** no collection has a null `collection_group_id`

#### Scenario: Groups outside the mapping are untouched
- **WHEN** the consolidation has completed
- **THEN** every group not named in the mapping, including "Arizona Geological Survey Digital Geologic Maps", "State Survey Geothermal Data", "Arizona Department of Mines and Mineral Resources" and "Oil & Gas Publications", still exists with its original collections

### Requirement: A perm_id SHALL be immutable and its prefix SHALL carry no group meaning

A `perm_id` SHALL NOT be rewritten when a collection changes group. The prefix
is the abbreviation of the group the collection belonged to when it was
created, and SHALL NOT be used to infer the collection's current group.

#### Scenario: Collection moved to another group
- **WHEN** a collection formerly in "Miscellaneous Maps" is moved to "Arizona Geological Survey - Contributed Reports"
- **THEN** its `perm_id` is unchanged and still begins `AGMM-`

#### Scenario: Consolidation preserves identity
- **WHEN** the consolidation has completed
- **THEN** the set of `perm_id` values in `public.collections` is identical to the set before it
- **AND** every row of `public.lineage` still resolves to a collection

#### Scenario: New collection in a consolidated group
- **WHEN** a collection is inserted without a `perm_id` into a consolidated group
- **THEN** its `perm_id` begins with that group's current abbreviation
