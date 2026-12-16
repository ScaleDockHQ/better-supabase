---
"better-supabase": minor
---

`toUbl(invoice, { profile: "xrechnung-3.0" })` writes the German XRechnung 3.0, and throws naming the `BR-DE` terms that are missing. `xrechnungFormat` renders it for `sendEInvoice`, and `xrechnungValidator()` checks a document offline against the EN 16931 and `BR-DE` rules of KoSIT's 2026-08-31 artefacts, pinned as `SPEC_PINS.xrechnung` and `SPEC_PINS.xrechnungArtefacts`. The Peppol document is unchanged. The offline rules now read unit prices with more than six decimals.
