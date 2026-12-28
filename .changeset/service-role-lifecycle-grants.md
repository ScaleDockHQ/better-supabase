---
"better-supabase": patch
---

Purging an organization and exporting its data no longer stop with "permission denied". `data_export_rows` and `purge_organization` run as `service_role`, and that role had no grant on some of the tables they read and delete from: tables of leases, rentals, contracts, catalog bundles, inventory, tasks, collections, owner statements, status actions and support sessions. Each of those tables now grants `service_role` `select` and `delete`, and nothing to `anon` or `authenticated`.

The purge also no longer fails on document links, printed documents and the lines of an approved expense report. Their guards still refuse every other delete.

`blocks.<name>.api` no longer writes an entry point for an internal helper of a block whose entity you renamed; `upgrade` drops one an earlier version wrote.

Run `better-supabase upgrade`, then generate and apply a migration.
