---
from: "0.103"
to: "0.104"
breaking:
  provider-record-type-keys: "The provider's `actionKeys.recordTypes` now applies to record types a block registers."
  reorder-supplier: "`setReorderSupplier` refuses a supplier that does not exist."
  extension-filled-columns: "Columns an extension fills are optional on insert."
codemods: []
---

# 0.103 to 0.104

## provider-record-type-keys

Only for a provider that maps a block's record type, such as `calendar_event`,
in `actionKeys.recordTypes`. Custom fields, subjects, relations, approvals and
pipelines now check that key.

Before `upgrade`, run `better-supabase doctor --only BS251`. For each function
it lists, grant the new key or set the old one in `blocks.<name>.permissions`.

## reorder-supplier

It fails with `INVENTORY_SUPPLIER_NOT_FOUND` when the supplier is not in the
level's organization. References that are already stored stay. Fix the code or
seed data that passes an id from another organization.

## extension-filled-columns

Passing such a column without `{ override: true }` already failed at runtime.
Run `better-supabase doctor --only BS303` before `gen` to list the calls, then
drop the value or pass `{ override: true }`. The typecheck does not find them.
A `gen.tables.<table>.insertOptional` entry for such a column can go.
