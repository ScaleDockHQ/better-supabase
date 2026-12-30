---
"better-supabase": patch
---

Purging an organization and exporting its data now cover six more tables. **The next purge of an organization deletes its rows in these tables, and an export contains them.** Until now those rows stayed in your database after a purge.

- `organization_profiles` and `organization_payment_accounts` of the organizations block, which hold the VAT number, the default rate and the IBANs.
- `import_refs` and `import_run_issues` of the imports block.
- `subject_views` of the share-links block. An export of one record now also contains its views: how often, when and by what kind of viewer. Exports leave out the `viewer` column, so they do not say who looked at the record.
- `order_kitchen_stations` of the orders block, with `kitchen` on. A purge that deletes a station no longer needs to ping the kitchen display, so it doesn't.

An organization you purged before this release can still have rows in these tables. Find them by looking for tenant ids that are no longer in your organizations table, and delete them yourself.

`organization_profiles`, `organization_payment_accounts` and `order_kitchen_stations` also get the restrictive `bsb_tenant_scope_*` policies that other tenant tables have. Members read them as before. If you added a policy of your own that shows these rows to people outside the organization, such as a public page with a VAT number, it stops working: read them through a `security definer` function instead.

`blocks.orders.tables.kitchenStations` now needs `options.kitchen`, and mapping it to `null` turns the kitchen off.

Run `better-supabase upgrade`, then generate and apply a migration. If you must keep some of these rows after a purge, copy them before you purge.
