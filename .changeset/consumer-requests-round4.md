---
"better-supabase": minor
---

Breaking: `ApprovalOutcome` from `better-supabase/workflow-sdk` now carries `decidedBy` and `comment`, and the `approval.approved`, `approval.rejected`, `approval.cancelled` and `approval.expired` outbox payloads carry them too (`ApprovalOutcomeEventData`). Code that builds an `ApprovalOutcome` itself must add both fields. `wakeOnApproval` takes a `token` option to pick the hook token from the outcome, and an `ApprovalHandle` can be disposed with `using`. The next `sync` of an app with the approvals block replaces the approvals functions that record those events.

Breaking: `StockLevelRead` and `InventoryLowStock` now carry `reorderQuantity`, `maxLevel`, `supplierType`, `supplierId` and `suggestedQuantity`, and `StockVariantRead` carries the variant's `onHand`, `allocated`, `available` and `incoming` summed over its locations. Code that builds these objects itself must add the fields. The inventory client adds `setReorderMaximum` and `setReorderSupplier`. The next `sync` of an app with the inventory block adds `max_level`, `reorder_supplier_type` and `reorder_supplier_id` to `stock_levels` with their checks, adds `set_reorder_maximum` and `set_reorder_supplier`, and replaces `inventory_overview`, `inventory_levels`, `page_inventory_levels`, `get_inventory_level` and `page_stock_variants`. A levels table of the app's can map the three columns to `null` to keep its shape.

A dry import run now answers `keys` from `upsertBatch`, the action and subject of each item, and keeps that map so `imports.resolve` finds keys an earlier batch of the run would create. The next `sync` of an app with the imports block adds the `import_dry_run_keys` table and replaces `import_upsert_batch`, `import_resolve` and `finish_import_run`.

`better-supabase/ai-sdk/workflow` exports `resumeUIStreamResponse`, which resumes a workflow run as a UI message stream at a UI part index, counts a negative start back from the tail, sends the tail index in a header and answers a status of the caller's choice for a missing run.

A field-encryption `sealed` entry takes `trigger: true` to write a trigger that seals plain values on insert and update. Generated SQL changes only for an app that sets it.

The inventory and invoices docs show how the three-way match reads an app's own purchase order lines by mapping the inventory block's purchase order tables.
