---
"better-supabase": patch
---

`toUbl` now states the tax the invoice counted, each line rounded on its own, so the VAT in the document matches the invoice's tax to the cent instead of moving a cent into the rounding amount, and it no longer refuses invoices with many lines whose rounding adds up. It throws when the invoice's subtotal or tax doesn't follow from its lines, and when the invoice has charges added after issue, such as dunning fees, which it used to leave out without a word.
