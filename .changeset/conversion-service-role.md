---
"better-supabase": patch
---

A conversion run by an automation can link its records. `relations.link` and `relations.unlink` refused the service role for a record type with a read permission, so `orders.from_quote` failed after it had made the order. The records must still exist in the organization. The default automation "Draft a quote for each won deal" is installed with the quotes block as documented, turned off.
