---
"better-supabase": patch
---

Doctor BS246 no longer reports a negated set test such as `col not in (select fn())`. It used to quote the test without its `not` and suggest the array form, and a negated test gets no index condition in either form. The policy rewrite leaves negated tests alone too.
