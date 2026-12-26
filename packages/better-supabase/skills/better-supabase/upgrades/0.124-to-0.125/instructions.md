---
from: "0.124"
to: "0.125"
breaking:
  optional-document-numbers: "A quote or an order can have no number."
codemods: []
---

# 0.124 to 0.125

The changelog does not mark this release as breaking, but code that shows a number stops compiling.

## optional-document-numbers

`Quote.number` and `Quote.identifier` are optional, and `number` on `Order`,
`OrderSummary` and `OrderStatusCard` is `string | null`. The type checker finds
the uses. `getOrder` used to return the text `"null"`, so drop a check for it.
