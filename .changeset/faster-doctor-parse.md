---
"better-supabase": patch
---

`better-supabase doctor` runs faster on a large project and reports the same findings. It reads source trees through oxc-parser's raw transfer where the platform supports it, starts the authorization provider's doctor (BS705) while the other rules run, looks up line numbers with an index instead of splitting the text again, and locates each SQL object once, in the files that name it.
