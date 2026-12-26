---
from: "0.127"
to: "0.128"
breaking:
  one-hashed-contract: "`gen` writes `contract.json` instead of `generated.meta.js` and `generated.functions.js`, and `gen.serverTables` is gone."
codemods: []
---

# 0.127 to 0.128

## one-hashed-contract

Remove `gen.serverTables` from `better-supabase.config.ts`; the config check
refuses it. Then run `better-supabase gen` and commit `contract.*` and
`contract.objects.json` beside `generated.ts`.

Imports of `generated.ts` stay the same. Search for direct imports of
`generated.meta` or `generated.functions`: read `schema.meta` and
`schema.meta.functions` instead. A bundler that copies files by name, such as a
Dockerfile or an Edge Function `static_files` list, needs `contract.json` and
`contract.js`.
