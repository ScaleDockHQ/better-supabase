---
"better-supabase": minor
---

`toUbl` writes an invoice whose totals are rounded once per VAT group. An app that sums unrounded line amounts per rate stores 11.88 for a line of 12.50 less 5%, while the line itself rounds to 11.87, and `toUbl` refused that invoice. Pass `rounding: { per: "vat-group" }` and the cents the lines miss go onto the largest line of each VAT category and rate, in its discount or in its price with a base quantity. Add `documentDiscount: { bps, amount }` when the app takes a discount on the whole invoice off the unrounded sums. The stored totals are stated as they are and are still checked, `toCii`, `xrechnungFormat` and `peppolBis3Format` take the same option, and without it the document is unchanged. See [totals rounded per VAT group](https://bettersupabase.com/docs/concepts/e-invoicing#totals-rounded-per-vat-group).
