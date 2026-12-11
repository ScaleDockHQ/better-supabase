---
"better-supabase": patch
---

Doctor keeps checking that migrations and schema files declare the same objects after `better-supabase upgrade` writes a guarded column step, such as the `default_rate` to `default_rate_minor` change in organizations. Before, that `do` block switched the BS376 and BS377 checks off for the whole migration history.
