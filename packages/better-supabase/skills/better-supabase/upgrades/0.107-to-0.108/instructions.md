---
from: "0.107"
to: "0.108"
breaking:
  configuration-error-kind: "`DbErrorKind` has a `configuration` kind, with status 409."
codemods: []
---

# 0.107 to 0.108

The changelog does not mark this release as breaking, but exhaustive code stops compiling.

## configuration-error-kind

Add the case to every exhaustive `createErrorMessages` map and `switch` over
`DbErrorKind`; the type checker finds them. Block functions raise it when the
tenant's setup can't serve a call, which used to read as `not_found`.
