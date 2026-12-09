---
"better-supabase": patch
---

`set_invoice_lines`, `set_quote_lines` and `set_deal_lines` answer a caller who can't read the invoice, quote or deal with `LINES_RECORD_INVALID`, the same answer as for an id that doesn't exist, and `update_invitation` answers a caller who can't read the invitation with `INVITATION_INVALID` instead of `INVITATION_EXPIRED`. A caller who can read the record gets the same answers as before. Doctor check BS125 also reports a function that gives such a caller a different not-found answer than a missing id gets.
