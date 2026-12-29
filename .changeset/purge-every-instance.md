---
"better-supabase": patch
---

Purging an organization and exporting its data now cover tables that were left out. **The next purge of an organization deletes its rows in these tables, and an export contains them.** Until now those rows stayed in your database after a purge.

- Every table of a second or renamed instance of a block, such as `maintenance_requests` when you install `tasks` again as `facilities`.
- Four tables behind an option: `asset_custody` (`custody`) and `asset_holds` (`holds`) of the assets block, `catalog_listings` (`listings`) of the catalog block and `stored_value_products` (`products`) of the stored-value block.

A person's own data export now also contains the rows they created or were assigned in a second instance.

An organization you purged before this release can still have rows in these tables. Find them by looking for tenant ids that are no longer in your organizations table, and delete them yourself.

The four tables grant `service_role` `select` and `delete`, and nothing to `anon` or `authenticated`. `asset_custody`, `asset_holds` and `catalog_listings` now also have row level security enabled. Their functions read and write as before, but a query of your own that reads one of these tables as `authenticated` needs its own grant and policy.

Run `better-supabase upgrade`, then generate and apply a migration. If you must keep some of these rows after a purge, copy them before you purge.
