---
"better-supabase": minor
---

Audit: `better_supabase.audit()` takes `redact_when` and `skip_when`, each a function `(old_row jsonb, new_row jsonb) returns boolean`. `redact_when` masks the `redact` columns only on rows it answers true for, for example a name only where `source <> 'internal'`, and a row `skip_when` answers true for writes no entry. Both are off by default, and `statement => true` refuses them.
