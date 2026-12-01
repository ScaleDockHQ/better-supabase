---
"better-supabase": patch
---

A quote line can now clear its discount with `discountKind: "none"`. The block's own lines table stores null, and an app's lines table stores the value its column type or `values` map gives `none`. A line can also clear its unit with `unit: null`.
