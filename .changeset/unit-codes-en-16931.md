---
"better-supabase": patch
---

`unitCodeOf("ha")` gives `H18` instead of `HAR`, because the EN 16931 rule BR-CL-23 refuses an invoice line with `HAR`. `HAR` and `NPR` leave `UNECE_REC20`; `unitCodeOf` turns them into `H18` and `PR`, so stored lines keep working.
