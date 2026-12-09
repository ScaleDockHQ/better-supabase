---
"better-supabase": minor
---

`better-supabase doctor` reports BS739 when the tax and accounting blocks are installed and an invoices entry maps `columns.lines.taxCode` to `null`. The accounting entry of an invoice then groups its lines by VAT rate alone, while the tax return sums each box by tax code, so tax codes that share a rate (0 percent exempt, reverse charge, intra-EU supplies, exports) post together and land in the wrong return box. The finding names `lines.taxCode` and asks you to map it to the column that holds each line's tax code.
