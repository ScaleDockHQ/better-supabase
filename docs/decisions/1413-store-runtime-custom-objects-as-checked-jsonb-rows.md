# 1413: Store runtime custom objects as checked jsonb rows

- Status: accepted
- Date: 2026-12-16
- Summary: The custom-objects block keeps tenant-defined entity types and their records in shared tables, checks every write in Postgres and never runs DDL at runtime

## Context

Apps on better-supabase ask for entity types their tenants define while the
app runs: a garage wants vehicles, a school rooms. The `custom-fields` block
adds fields to records the app already has, but not new kinds of record. The
records of such a type need what a real table gives: typed values, required
fields, unique values, relations that stay inside the tenant, sorting and
filtering that use an index, a title for search and links, permissions, events
and write safety.

A tenant action can't run DDL: users have no DDL rights, `supabase/schemas` and
the migration history would no longer describe the database, and every tenant
would end up with a different schema.

## Decision

The `custom-objects` block stores definitions in `custom_objects` and
`custom_object_fields`, and every record of every object in one
`custom_object_records` table with its tenant, object, `object_key`, `title` and
`data jsonb`. The field types are a closed set (text, long text, number, money,
date, datetime, boolean, select, multi select, relation, user, email, url).

- A `before` trigger checks `data` against the object's live fields on every
  write, whoever writes it: unknown keys, types, required fields, select
  options, relations in the same tenant and active members. It also sets
  `object_key` and the title from the title field.
- An `after` trigger keeps two side tables: `custom_object_unique_values` with
  a primary key on `(tenant, field, value)`, which makes Postgres refuse a
  duplicate even between concurrent writes, and `custom_object_index_values`
  with one typed value per indexed field, indexed by `(field, value, record)`
  for text, numbers and instants. Equality filters use a `jsonb_path_ops` GIN
  index on `data`. Range filters and sorts need an indexed field.
- Caps are block options (`maxObjects` 50, `maxFields` 200). A per-plan record
  limit is the manifest's `limits` and `meters` on `createRecord`.
- Field changes that could lose or reinterpret data are refused unless every
  stored value fits the new definition. Objects and fields are archived, never
  deleted.
- Records register as one subject type, `custom_object_record`, because the
  subject registry is fixed when the SQL is generated.
- Permissions are `custom_objects.read`, `.write` and `.manage` on the tenant.
  The optional `objectScope` option adds grants on one object through the
  provider's scope check, so the library names no authorization library.
- Writes take `expectedVersion` (the row's `updatedAt`, ADR 0809), and creates
  take an `idempotencyKey`. `customObjectSql` exports a definition as
  declarative SQL for a real table.

## Alternatives considered

- A table per object, created at runtime: needs DDL for users and breaks the
  schema diff, RLS review and generated types.
- An entity-attribute-value table with a row per value: every read becomes a
  pivot, and a record write touches many rows. The side tables keep that cost
  for unique and indexed fields only.
- Expression indexes per field: the index set would change at runtime, which is
  DDL again.
- One subject type per object: needs a regenerated subject registry, and so a
  migration, for every object a tenant defines.
- Field-level masking through `field-access`: that block masks columns, and a
  field is a key inside one `jsonb` column. Left as a follow-up.

## Consequences

Tenants add objects and fields without a migration, and the database enforces
the definition for every writer, including jobs on the service role and trash
restores. Each write of a record with unique or indexed fields also writes the
side tables, and a field change that turns on `unique` or `indexed` rebuilds
that field's rows in one statement. An object that outgrows runtime definition
moves to a real table through `customObjectSql` and a data migration. Revisit
if a tenant needs per-field access control or more than a few hundred thousand
records per object with sorts on fields that are not indexed.
