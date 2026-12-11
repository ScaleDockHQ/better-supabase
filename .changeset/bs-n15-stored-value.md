---
"better-supabase": minor
---

New `stored-value` block for credits, prepaid packs and gift cards that a business sells to its own customers. A wallet holds lots with an optional expiry, spent earliest expiry first, and a spend that is short fails and takes nothing. A pack counts units such as lessons or hours, a gift card is redeemed by a code the table keeps only as a hash, and every issue, use, expiry, refund and restore posts on the ledger. Value that was paid for is a deferred revenue liability that books as revenue when it is used or expires, and `liability` reads what is outstanding. ADR 1361 records the design.
