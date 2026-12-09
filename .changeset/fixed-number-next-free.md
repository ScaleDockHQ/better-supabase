---
"better-supabase": minor
---

`set_fixed_number` takes a third argument, `'next_free'`, for imports: when another row already holds the historical number, an entity the numbering block has no sequence for and whose block counts its own numbers (work items, cases, deals, risks, inspections, RFQs, production orders, samples, maintenance requests and donation receipts) takes the next free number instead of failing, and `import_upsert_batch` reports the item warning `IMPORT_NUMBER_REASSIGNED`. Without the argument a taken number still fails.
