# 1326: Wait on Storage object versioning for drive revisions

- Status: deferred
- Date: 2026-12-09
- Summary: Wait on Storage object versioning (public alpha) for drive revisions; the SQL revisions stay, with five conditions to adopt

## Context

Supabase Storage put object versioning and lifecycle policies into public
alpha on 2026-12-01 ([versioning](https://supabase.com/docs/guides/storage/buckets/object-versioning),
[lifecycle policies](https://supabase.com/docs/guides/storage/buckets/lifecycle-policies)).
A versioned bucket keeps earlier copies on overwrite, a delete adds a delete
marker, and a lifecycle rule expires noncurrent versions on a schedule.

The `drive` block already models revisions in SQL: `drive_upload_revision`
(`src/sql/modules/drive-files.ts`) makes a pending attachment for a new
revision of a file, and `attachments-versions` keeps each version with its own
object. Revisions are rows the app lists, restores and permission-checks, so
they work on every Storage deployment and under every policy better-supabase
generates.

What the alpha gives and lacks, as the docs state it today:

- A bucket can pause versioning but never turn it off, so enabling it is
  one-way.
- Lifecycle rules apply to the whole bucket and expire noncurrent versions
  only. There are no prefix or tag filters, no current-version expiry and no
  incomplete-upload cleanup.
- `ListObjectVersions` is not implemented over S3.
- An expired version is deleted for good, and a select policy that lets a user
  read an object also lets them read its noncurrent versions by `versionId`.
- Self-hosted Storage has versioning off unless `STORAGE_VERSIONING_ENABLED`
  is set.

Invariant 8 and the repo standard say not to build on an unpinned or alpha
upstream surface without a pin and a way back.

## Decision

Wait. `drive` keeps its SQL revisions, and no block, adapter or doctor rule
reads or writes Storage object versions. Nothing in the library depends on the
alpha API.

Adopt it behind an optional `drive` setting (revisions kept in Storage, with the
SQL row holding the `versionId`) when all of these hold:

1. Versioning and lifecycle policies leave alpha, or ship with a documented
   stability promise.
2. Lifecycle rules can filter by prefix, so drive buckets and other buckets in
   one project can keep different retention.
3. The SDK or the S3 API lists and restores versions, so the app needs no
   private endpoint.
4. A policy can limit noncurrent versions apart from the current object, so a
   revoked reader cannot fetch an old `versionId`. Until then, generated
   storage policies would need a new rule that denies `versionId` reads.
5. The local CLI stack and the pinned Storage image support it, so the pgTAP
   and integration suites can cover it.

Revisit when Supabase announces beta, or when 2 and 4 land, whichever is first.

## Alternatives considered

- **Adopt now.** Native copies would drop the extra rows and objects drive
  writes per revision. Rejected: the one-way switch, bucket-wide retention and
  the unfiltered `versionId` read break the per-tenant permissions drive
  enforces, and an alpha API can change under a published block.
- **Reject for good.** Rejected: storing copies in Storage is the likely
  end state, and the conditions above are concrete enough to revisit.
- **Offer it as an opt-in alpha setting.** Rejected for the same reason as
  adopting: a setting is a public API that needs `apiVersion` handling.

## Consequences

Drive revisions keep working on hosted and self-hosted stacks and cost one
object per revision. The decision costs nothing to reverse. A doctor rule that
warns about a versioned bucket without a lifecycle policy waits for the same
conditions.
