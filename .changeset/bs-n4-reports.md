---
"better-supabase": minor
---

Adds the `reports` block (ADR 1370). Declare the tables a report may use with `defineReportEntity`, save report definitions with filters, row and column groupings, date buckets and measures, and run them as the caller, so row level security decides which rows every group and total counts. `pivotRun` lays the cells out as a pivot, dashboards hold panels over saved or inline reports with a per-panel error for a panel the caller may not run, and exports queue a job on `reports_export` that runs as the requester. New permissions are `reports.read`, `reports.write`, `reports.manage` and `reports.export`.
