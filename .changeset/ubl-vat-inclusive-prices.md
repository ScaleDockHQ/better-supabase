---
"better-supabase": minor
---

`toUbl` writes invoices and credit notes whose prices include VAT, converting each line to its net amount and net price so the document's totals equal the invoice's stored gross total to the cent. It can state chosen lines as document charges (`documentCharge`) and takes the discount reason code (`discountReason`). `toUblDebitNote` writes charges added after issue, such as WIK collection costs, as a debit note that refers to the original invoice.
