---
"better-supabase": minor
---

Task material lines carry a price: `description`, `unitAmount`, `unitCost`, `taxRateBps` and `billable`, set through `upsert_task_material_line`. `task_material_totals` sums the amount, tax, cost and unbilled amount of a work item, and `mark_task_materials_invoiced` records which lines were invoiced, after which they can't change. Run `better-supabase upgrade` and generate a migration: `tasks@11` adds the nullable columns and `billable` (default true) to the material lines table.
