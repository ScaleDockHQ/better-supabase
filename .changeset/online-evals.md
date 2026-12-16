---
"better-supabase": minor
---

`ai-evals` scores production answers and checks its judges. `createEvalMonitorJob({ evals, monitors })` scores a sample of the finished `ai-chat` runs on a schedule, keeps the scores without the text, and calls `onStatusChange` when the pass rate falls under `alertBelowBps` or recovers. `evals.calibrations.measure` runs a judge over answers people graded and stores how often they agree, and `runs.create({ requireCalibration: { minAgreementBps: 8500 } })` refuses a judge without such a record. Items and runs have a `split` of `main` or `holdout`, so held-out cases stay out of a normal run and of the promptfoo export. `traceEvaluations()` from `better-supabase/otel` writes each verdict as a `gen_ai.evaluation.result` span event. The module goes to version 3: run `better-supabase upgrade` and create a migration. The SQL function `create_eval_run` gains two optional arguments, so a direct caller that passes arguments by name needs no change.
