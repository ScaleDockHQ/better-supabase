---
"better-supabase": patch
---

An organization export now contains ten more tables. A purge already deleted their rows together with a parent row, but the export left them out, so an organization that exported its data and then left lost them. The purge report now also counts them, and a restore can write them.

- `activity_recordings`, `activity_transcript_segments`, `activity_notes` and `activity_note_actions` of the activities block, with `recordings` on. The export holds the transcript text and the notes, not the audio file.
- `asset_meter_readings`, `asset_due_checks` and `asset_identifiers` of the assets block.
- `booking_series` of the bookings block, with `recurring` on.
- `order_kitchen_routes` and `order_line_preparations` of the orders block, with `kitchen` on.

Exports you made before this release don't contain these rows. Request a new one if an organization is about to leave.

These tables, except `asset_meter_readings` and `asset_identifiers`, also get the restrictive `bsb_tenant_scope_*` policies that other tenant tables have. Members read them as before, and customers still see their own recurring bookings. If you added a policy of your own that shows these rows to people outside the organization, it stops working: read them through a `security definer` function instead.

Mapping one of the recordings, series or kitchen tables in `blocks.<name>.tables` now needs the option that creates it, and mapping it to `null` turns that option off.

A meter reading that an import run writes may be lower than the one before it without a reason, because a restore writes readings in any order. The meter reading import still gives such a reading the reason `import`.

Run `better-supabase upgrade`, then generate and apply a migration.
