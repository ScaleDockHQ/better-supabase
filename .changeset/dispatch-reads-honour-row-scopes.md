---
"better-supabase": patch
---

The dispatch reads honour the scopes that `row-scopes` declares on `work_order`. The lists, the page and its counts, the board, a technician's day, the plan inputs, and a work order with its parts, bookings, journals, progress and posting run as `security definer`, so the `bsb_row_scopes` policy did not reach them and a scoped member saw every work order. Nothing changes without `row-scopes` or without a scope on `work_order`. Run `better-supabase upgrade` and apply the new migration.
