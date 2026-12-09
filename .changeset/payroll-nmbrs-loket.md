---
"better-supabase": minor
---

`better-supabase/blocks/payroll-export` adds `nmbrsPayrollFormat` and `loketPayrollFormat`, `PayrollExportFormat`s that write the Nmbrs variable wage components import and the Loket.nl "variabele gegevens" import as CSV. You map employee numbers and the provider's codes for worked hours and leave types; a line with no mapping fails `exportRun` with an `invalid_input` error. The column layouts are assumptions, because neither provider publishes one: they are pinned as `SPEC_PINS.nmbrsImport` and `SPEC_PINS.loketImport`.
