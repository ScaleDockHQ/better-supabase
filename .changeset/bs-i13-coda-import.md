---
"better-supabase": minor
---

The banking block reads CODA files with `parseCoda`, puts a Belgian structured communication (OGM) in `structuredReference` so `suggestMatches` finds the invoice, adds a `BankFileDelivery` port for services that deliver statement files, and `syncDelivery` to import what they deliver.
