---
"better-supabase": patch
---

The `better-supabase` skill now ships `references/ui-recipes.md` as a 22 KB index with one file per recipe in `references/ui-recipes/`, instead of one 945 KB file that no agent could load. CI checks the shipped skills against the Agent Skills limits and token budgets.
