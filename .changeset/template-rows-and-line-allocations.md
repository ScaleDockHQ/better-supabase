---
"better-supabase": minor
---

Templates: a rows starter that `sync` keeps with a packed body forks without a stored row, because `unpack_template` now builds the rows from the body. The `after_<entity>_clone` hook of tasks, quotes and invoices also gets the source id and the overrides. Template rows get restrictive policies that need `templates.read` to read them and `templates.manage` to write them (`policies: true` for an app type). `instantiate` checks `templates.read`, `templates.apply` and the template's organization before it reads anything else. `pack` and `unpack_template` now check `templates.manage`, and the client gains `pack`.

Inventory: `inventory_variant_levels` sums stock per variant over the active locations, with backorders and a status, and `release_line_allocations` and `transfer_line_allocations` release and move stock by document line through `release_allocation` and `transfer_allocation`.

Expenses: `expense_self_decides_many` reads the members who hold the approve key once per organization instead of once per member of every expense.
