---
"better-supabase": patch
---

`upgrade` and `doctor` skip rendering the configured block bodies for the adoption check when their writes are already cached, keep the bodies for the rest of the command, and on a cold cache render only the default SQL of the blocks that can write into a configured block's tables. The output is unchanged.
