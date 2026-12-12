---
"better-supabase": minor
---

`runs.setCost` in the ai-chat block takes a `runId` as well as a `generationId`, and with the usage block installed it meters the cost on `ai.cost_micro_usd` (the new `costMeter` option) once per run, as `runs.release` now does with a cost it is given. Run `better-supabase upgrade` and generate a migration: `set_ai_run_cost` gains a fourth argument, `run`, and the upgrade drops the three-argument function.
