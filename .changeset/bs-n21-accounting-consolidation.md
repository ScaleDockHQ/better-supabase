---
"better-supabase": minor
---

Add entities, intercompany postings and a consolidation report to the `accounting` block. Entities are codes in the `entity` and `affiliate` dimensions with their own books currency, `postInterentity` books both sides of a charge in one transaction, and `consolidate` translates each entity at average, closing or historical rates, removes the intercompany lines and returns the translation difference without posting anything. A new `accounting.consolidate` permission gates the report.
