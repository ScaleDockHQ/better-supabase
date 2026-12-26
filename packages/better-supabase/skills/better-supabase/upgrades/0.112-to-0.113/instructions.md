---
from: "0.112"
to: "0.113"
breaking:
  unused-table-grants: "Four block tables lose a `select` grant no policy of the block used."
codemods: []
---

# 0.112 to 0.113

The changelog does not mark this release as breaking. An app that never reads these tables directly has nothing to do.

## unused-table-grants

`subject_views`, `subject_user_state` and `reminder_deliveries` no longer grant
`select` to `authenticated`, and `tags` does so only in tenant scope. If your
app reads one of them through a policy of its own, grant `select` in your
schema before you apply the migration.
