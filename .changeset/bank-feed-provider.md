---
"better-supabase": minor
---

Add a bank feed provider port to `better-supabase/blocks/banking`: `BankFeedProvider` (`apiVersion: 1`) links an account (`startLink`, `finishLink`), renews a consent and reads transactions page by page with a cursor, and `pontoProvider` implements it for Ponto. A new `bank_connections` table holds the consent end and a `credential_ref`, never a token, and `notifyExpiringConsents` records `bank_connection.renewal_requested` before a PSD2 consent ends. `import_bank_statement` now also skips a transaction that an earlier statement of the account holds under another id (same day, amount and end-to-end id, structured reference, or counterparty and remittance), so a feed over a day a CAMT.053 file covered adds no duplicates. The migration adds `bank_connections` and four functions: run `better-supabase upgrade`.
