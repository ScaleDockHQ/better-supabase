---
"better-supabase": minor
---

`db diff` on a local pg-delta project reuses its last plan while the schema files and the stack are unchanged, so a diff that finds nothing new no longer pays for a full pg-delta plan.

- The plan is kept in `node_modules/.cache/better-supabase/plans/plans.json`, keyed on the schema files, the pg-delta, pg-topo, Node.js and CLI versions, and a fingerprint of the stack's database: the row versions of every Postgres catalog, the pg_cron, pg_partman and pgmq tables pg-delta reads, and the server's version, settings and available extensions. Any DDL, grant, comment, role or extension change, also one made directly on the database, plans again.
- A reused plan creates no shadow database. On a schema of 686 tables the plan took 36 to 76 seconds and a cached run took 154 ms (median of five).
- `--no-cache` plans again, `--prove` always plans, and `cache purge` deletes the stored plans. The JSON envelope reports `data.cache` as `hit`, `miss` or `off`.
