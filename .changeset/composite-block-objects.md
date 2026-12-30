---
"better-supabase": patch
---

A composite block such as `governance` now works in every form of `blocks`. Listed as an object (`{ "block": "governance" }`), next to any other object, or as a key, it made `upgrade`, `add`, `remove` and `config operations` fail with `there is no SQL module "governance"`. A setting on a composite without SQL of its own, such as `schema`, now fails with an error that names the parts to set it on.
