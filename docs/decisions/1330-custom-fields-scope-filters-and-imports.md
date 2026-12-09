# 1330: Custom fields scope to a parent, filter and sort lists, and map from import columns

- Status: accepted
- Date: 2026-12-09
- Amends: [156](archive/0156-field-packs-and-registered-entities.md)

## Context

A survey of `custom-fields` against Odoo property fields, Frappe custom fields
and Twenty found three gaps. A field applied to every record of its type, so
a field that only makes sense on one pipeline's deals showed on all of them.
A list could not filter or sort on a custom value, and a CSV column had no way
onto a field. The `field_value` import target, the field packs and the form
binding already existed. `search`, `saved-views` and `document-templates` do
not read custom fields at all.

## Decision

- **Parent scope.** `field_definitions` gains nullable `scope_type` and
  `scope_id` (normalized layout). `blocks.custom-fields.options.scopes` maps a
  record type to its scope types and the column of the record's table that
  holds the parent's id, for example `{ deal: { pipeline: "pipeline_id" } }`.
  `scope_field_definition(definition, scope_type, scope_id)` sets or clears a
  scope; `list_subject_field_definitions(tenant, type, id)` returns the
  definitions that apply to one record. `set_field_value`, `update_field_value`
  and `import_field_value` refuse a scoped field on a record of another parent
  (`CUSTOM_FIELD_SCOPE_MISMATCH`, `IMPORT_ITEM_INVALID` for an import), and
  `get_field_values` leaves out the values of a scope the record left. The key
  stays unique per tenant and entity: two parents cannot reuse one key yet.
- **Filter and sort.** The tables answer only to the block's functions, so a
  list that runs as the caller cannot read them. Three definer helpers
  (`field_filter_subjects`, `field_sort_definition`, `field_sort_value`) check
  `custom_fields.read`, leave sensitive and encrypted fields out and read
  through the values table's key. `page_deals` takes `fields: { <key>: value |
  [values] }` (each named field must hold one of the values, an exact text
  match) and the sorts `field` and `fieldNumber` with `sortField`. The TypeScript
  `page` takes the same as `filters["field.<key>"]` and `sort.by`
  `field.<key>` or `fieldNumber.<key>`, behind `EntityListSurface.customFields`.
  Other list functions adopt `fieldListParts` the same way.
- **Imports.** `fieldValueItems(rows, { entity, keyColumn, columns })` turns a
  parsed table and a column-to-field mapping into `field_value` items.

## Consequences

- The filter is an exact text match over the stored text. A range or a
  `contains` operator, a filter on `option` ids and per-parent key reuse are
  follow-ups.
- A sort evaluates one probe of the values table per row. It reads the same
  rows the page already scans; a keyset order over millions of deals wants an
  indexed sort column, which this does not add.
- The five new functions are `security definer`, because the field tables have no permissive policy. The `security-definer-functions` baseline of `custom-fields` rises from 80 to 110 (it counts every layout's render).
- `search`, `saved-views`, `document-templates`, generated Standard Schemas and
  OpenAPI, and `dependsOn` rules are not built here.
