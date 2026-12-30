---
"better-supabase": minor
---

An `on=pipelines` table tag now holds a pipelines binding: `@bsb on=pipelines stage=stage_id pipeline=pipeline_id categories.qualified=open categories.won=success`. It takes `stage`, `pipeline`, `entered-at`, `amount`, `currency`, `probability`, `owner`, `scope`, `variant` and `categories.<name>`. It was ignored before when it had any of these keys. An entry with `status`, `stages` or `brands` stays in the config.

Breaking: the `@bsb lifecycle` table tag is retired, and `TABLE_FEATURES` and `TableFeature` no longer list `lifecycle`. The tag couldn't hold the categories the `pipelines` block requires, so `better-supabase upgrade` stopped with "categories must map each category to open, success or failure". Write an `on=pipelines` tag instead. Nothing reads a `lifecycle` tag that is left, and doctor BS703 reports it with the replacement.
