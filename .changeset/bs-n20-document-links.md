---
"better-supabase": minor
---

New `document-links` block: link a document to the documents made from it with the open quantity of every line. `copy` creates a draft of another type (quote to order, order to delivery or invoice) through your build function and links its lines in one transaction, and a link that takes more than a line has left is refused. Cancelling a copy hands its quantity back, cancelling a document that has a live copy fails, and `close` and `reopen` stop further copies without a ledger or stock effect. Documents with a pending approval can't be copied, closed or cancelled.
