---
"better-supabase": minor
---

Add the `project-budgets` block. A project gets a budget in hours and money with task and person lines and warn and stop thresholds, and the block reports profitability from the rate card, time entries and invoices, unbilled time by age and a billing preview. A budget in `stop` mode makes `check` fail with `PROJECT_BUDGET_STOPPED` once the project has used it up.
