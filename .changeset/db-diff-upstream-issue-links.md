---
"better-supabase": patch
---

`db diff`'s refusal of default privilege changes, extension drops and grants in `public` now links the two upstream issues behind it, supabase/pg-toolbelt#739 and supabase/cli#8041, next to the docs section. The refusal and `--allow-platform-statements` can go once a library caller can get a shadow with the Supabase platform baseline. No behavior changes.
