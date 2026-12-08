---
"better-supabase": patch
---

A `$rpc` result that fails its `returns` schema is still a `validation` error, and now also carries `source: "returns"` and the function's name in `function`, so a caller can answer it as a server fault (500) and keep 4xx for invalid input. Existing checks on `kind === "validation"` keep matching, and the error's `status` stays 422.
