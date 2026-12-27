---
from: "0.105"
to: "0.106"
breaking:
  organization-attribute-keys: "`create_organization` and `update_organization` refuse unknown `attrs` keys."
  import-chunk-waiting: "`chunks.process` can answer `waiting`."
codemods: []
---

# 0.105 to 0.106

The changelog does not mark this release as breaking. It lists both as behavior changes.

## organization-attribute-keys

A key that is no attribute column used to be dropped, and now fails with
`ORGANIZATION_ATTRIBUTE_UNKNOWN`. Add the column, or list the key in
`organizations.options.hookAttributes` when a `before_organization_*` hook
reads it.

## import-chunk-waiting

An exhaustive `switch` over `ImportChunkOutcome["status"]` needs the case.
Treat it as `skipped`.
