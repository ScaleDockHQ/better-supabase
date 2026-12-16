---
"better-supabase": minor
---

The webhooks block moves to version 9. An endpoint's owner is now whoever last pointed it: a signed-in caller who creates it, changes its URL, event types, record tables or owner, or turns it back on becomes the owner, the deliveries queued for the old owner are dead-lettered, and `redeliver_webhook` refuses one queued before the change (`WEBHOOK_DELIVERY_OWNER_CHANGED`). Each delivery stores its event's read permission in `read_permission`, members read every delivery column but `payload`, and `get_webhook_delivery` returns `payload` only to a caller who holds that permission. On adopted tables the block adds `owner_changed_at` to the endpoints table and `read_permission` to the deliveries table; drop `payload` from the deliveries table's `expose` entry and set `read_permission` in your own triggers that queue deliveries.

A block's whole-table grant no longer widens a table that `expose` lists: every module leaves the grants of an exposed table to the `grants` module, so a column list such as `select(*, -cost_rate_cents)` on `time_entries` holds. Run `better-supabase upgrade` and apply the new migration.
