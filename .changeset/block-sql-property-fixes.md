---
"better-supabase": patch
---

Block SQL fixes found by property tests over the block options:

- The `partners` and `projects` blocks turn on row level security and revoke client access on their tables (`partners`, `partner_members`, `partner_scopes`, `project_updates`, `project_initiatives`, `project_links`), as every other block table does. Reads and writes go through their functions, as before.
- `audit`, `impersonation`, `partners`, `record-shares` and `read-sets` create their schema when you move them out of `better_supabase` with `schema`. Before, the SQL created tables in a schema that did not exist.
- A block over your own tables indexes each key and foreign key column it adds when no index on the table starts with it.
- `subject_views`, `subject_user_state` (share-links) and `reminder_deliveries` no longer grant `select` to `authenticated`, and `tags` grants it only in tenant scope. No policy of the block read them, and no tenant scope bounded a policy your app adds. If your app reads one of these tables through its own policy, grant `select` in your schema too.
- `audit` with `eventRoles: []` and `notifications` with `priorities: []` now fail with a message that names the option. Before, they wrote SQL that does not parse.
