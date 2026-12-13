---
"better-supabase": patch
---

Fixes from a review of the library and its blocks.

- Session memos in one process are now kept per verifier setup, so two servers with a different issuer, audience, JWKS or secret no longer share a verified session.
- Array columns keep their JSON types instead of a codec, and a bigint or Temporal value the database sends that can't be parsed is an `invalid_value` error in the result.
- The durable cache dates an entry from the start of its fill, so a slow fill can't overwrite a newer entry.
- The canonical JSON behind version, signature and agent checkout hashes calls `toJSON` and throws for a `Map`, a `Set` or another object that is not plain JSON.
- E-invoices support the VAT categories O, L and M, and the validator checks BR-CO-17 with the one-unit tolerance of EN 16931. `toUbl` throws when a category's line tax drifts by a whole unit or more from its booked tax.
- SEPA identifiers are checked against the SEPA character set, and a pain.008 creation time keeps its zone.
- The issuer check treats every 10.x address as private.
- Phone normalizing drops a `(0)` trunk prefix in international numbers and reads 11-digit NANP numbers, and name casing reads letters from every script.
- A CSV export whose first page fails answers with `application/problem+json`.
- List filter values can hold commas, written as `\,`, and facet counts no longer reach prototype keys.
- XML output drops characters XML 1.0 can't hold and leaves out empty elements.
- `formatMoney` uses the currency's minor units unless you pass digits.
- The read-replica cookie is always `Secure`.
- A failing usage meter no longer stops the app's own `after` hook.
- Teams: deleting a member who is not on the team returns `false` and records nothing, and adding a member who is already on it records no second event.
- Billing: a status change for a commission entry that does not exist raises `BILLING_COMMISSION_MISSING`, and the contract and commission tables have RLS on.
- Leases: a renewal that overlaps another active lease of the unit raises `LEASE_OVERLAP`.
- Record retention goes on past records that keep failing, so they no longer hold back the records behind them.
- Share links: `maxUses` on a links table without `use_count` raises `SHARE_MAX_USES_UNSUPPORTED` instead of creating a link that never runs out.
