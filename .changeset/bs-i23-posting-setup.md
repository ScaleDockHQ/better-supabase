---
"better-supabase": minor
---

The accounting block gets a posting setup matrix: `savePostingSetup` maps a customer group and a product group to the sales, sales discount, cost of goods and purchase accounts, posting resolves a line's account from the most specific row and falls back to its role with a warning, and `postingGaps` lists the combinations in use that no row covers.
