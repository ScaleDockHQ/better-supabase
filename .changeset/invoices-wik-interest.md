---
"better-supabase": minor
---

The invoices block exports pure functions for Dutch collections: `wikCollectionCosts` applies the WIK collection-cost scale (at least EUR 40, at most EUR 6,775, with VAT only when the creditor cannot deduct it), `wikChargeableFrom` applies the 14-day notice a consumer must get first, `wikCollectionCostCharge` returns the charge for `charge()` in the dunning flow, and `lateInterest` computes statutory or commercial interest per day, compounded yearly, from the dated `STATUTORY_INTEREST_RATES` and `COMMERCIAL_INTEREST_RATES` tables or the app's own.
