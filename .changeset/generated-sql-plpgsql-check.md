---
"better-supabase": patch
---

Generated SQL now passes `supabase db lint` when an app maps block columns onto its own enum or uuid columns: the billing lists, timesheet list, task triage functions, invoice allocation, invoice and quote imports and calendar rule writes cast to the column type, and the pgTAP import fixtures use the imports block's column names.
