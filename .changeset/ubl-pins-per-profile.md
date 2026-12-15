---
"better-supabase": minor
---

`SPEC_PINS.ubl` splits in two: `SPEC_PINS.ublEn16931` (2.1) is what `toUbl()` writes for EN 16931, Peppol BIS Billing 3.0 and NLCIUS, and `SPEC_PINS.ubl` (2.5) is the newest release `fromUbl()` reads. Code that read `SPEC_PINS.ubl` as the version of an invoice should read `SPEC_PINS.ublEn16931`. `fromUbl()` also reads the collection lines UBL 2.5 adds.
