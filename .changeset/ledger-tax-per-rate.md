---
"better-supabase": patch
---

An invoice's accounting entry now books the revenue and tax the invoice itself counted per tax rate. `accounting_invoice_lines` split the invoice's totals over the rates with weights of its own, which left out a line's `discountAmount` and `fixedTax` and weighed prices that include tax as if they didn't. The entry balanced and its totals were right, but an invoice with several rates and any of these put part of its revenue or tax under the wrong rate. The same goes for the expense and deductible tax of a purchase bill.

The entry now reads `invoice_totals_by_rate`, so it agrees with the invoice's tax lines. With `totals: "app"` the totals the app stores are still split over those rates in proportion. A purchase bill still books one expense line per set of line dimensions, and now one tax line per rate.

Tax on a tax code without an account now books to the account of the `tax_payable` role, or `tax_receivable` on a purchase bill. It went to `suspense` even when those roles had an account, and `accounting_tax_report` then counted the tax as part of the base and reported a tax of 0. For such a code the report now counts a line on either role's account as tax.

Run `better-supabase upgrade`, then generate and apply a migration. It changes new entries only: entries booked before it keep their amounts. If you file tax from the ledger, compare the revenue and tax lines of your posted `invoice` entries with `accounting_invoice_lines`, look for tax on the suspense account, and correct the periods that differ.
