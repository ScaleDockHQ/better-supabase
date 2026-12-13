---
"better-supabase": minor
---

The banking block exports SEPA direct debit helpers. `mandateSequence` picks a collection's sequence type (FRST, RCUR, FNAL or OOFF) from a mandate and refuses a revoked or completed one, `revokeMandate` records a revocation, and `directDebitBatch` writes a pain.008 file for the bank and returns the mandates counted on.
