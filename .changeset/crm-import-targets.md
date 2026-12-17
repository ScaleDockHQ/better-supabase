---
"better-supabase": minor
---

The `pipelines`, `deals` and `activities` blocks contribute import targets, so a CRM moves over through the `imports` block by external key: `pipeline` and `pipeline_stage` write through `upsert_pipeline` and `upsert_pipeline_stage`, `deal` creates through `create_deal` (a won or lost deal lands on a won or lost stage, which the import adds when the pipeline has none) and names its pipeline, stage, company and person by ref, and `activity` logs on the deal, person and company it names. A re-import updates the record it wrote before. Each block's page lists the fields.
