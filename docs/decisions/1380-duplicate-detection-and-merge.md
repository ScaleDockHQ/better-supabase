# 1380: Duplicate detection and merge as a block over subject types

- Status: accepted
- Date: 2026-12-11
- Summary: Duplicate detection and merge is a block over subject types: match keys queue candidate pairs, and a merge moves every reference to the survivor and leaves a redirect

## Context

Apps that hold customers, contacts or leads end up with the same person twice.
HubSpot, Zoho and Salesforce ship duplicate rules and a merge, and Odoo merges
similar leads. In this repository `contacts` and `assets` merge their own
records (`recordMergeFunction`), and ADR 0072 lets every module move its
subject rows when any record merges, through `merge_subject_refs`. What was
missing is the part before the merge, finding the pairs, and a merge for a
record type that has no block, such as an app's own `customers` table.

## Decision

A `duplicates` block works over the record types under `blocks.duplicates.on`
(subjects), with four per-type keys: `match` (column to normalization kind),
`references` (columns of other tables that point at the record), `fill`
(columns the survivor takes when its own are null) and `drop` (`delete` or
`keep`).

- `scan_duplicates` normalizes each match column in SQL (`email`, `phone`
  by its last nine digits, `identifier`, `text`, and `name` as sorted words)
  and queues each pair that agrees in `duplicate_candidates`, with the agreeing
  columns as `reasons`. A decided pair is never reopened. The pairs of one key
  are capped by `max_pairs`.
- `merge_duplicates` locks both records, fills, repoints `references`, runs
  `merge_subject_refs` so every installed module moves its rows, snapshots the
  removed record into `duplicate_merges`, closes the pair and removes the
  record, in one transaction. The block's own handler marks other open pairs
  that name the removed record `stale` and repoints older redirects, so a chain
  of merges resolves in one step.
- `resolve_merged_record` follows `duplicate_merges` to the survivor.
- Permissions are `duplicates.read`, `duplicates.manage` (scan, dismiss) and
  `duplicates.merge`. Only the functions read `duplicate_merges`, because the
  snapshot holds the whole record.
- A merge records `duplicate_merge.created` and `subject.merged`; the second
  carries the audit entry. A dismissed pair records `duplicate_candidate.rejected`,
  because the naming rules ban the verb `dismissed`.

## Alternatives considered

- Fuzzy matching with `pg_trgm`. It needs an extension, and a similarity
  threshold has no good default; `name` matches words in any order instead.
- Reading foreign keys from the catalog. Declared `references` stay explicit
  and reviewable; a later change can fill them from entity metadata.
- Soft-deleting the removed record. Apps differ, so `drop: keep` leaves the
  record for the app's own archive column.

## Consequences

- A unique key that both records hold on a moved table fails the merge; the
  app resolves it first or merges by hand.
- `contacts` and `assets` keep their own merge functions; their merges run the
  same handler, so candidates of those types go stale too.
