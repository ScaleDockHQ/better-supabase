---
"better-supabase": patch
---

`better-supabase config operations` and `blockOperations(config)` return the operations of blocks the config lists by name, such as `blocks: ["subscriptions"]`. They returned nothing for that form unless `sql` set a default such as `sql.schema`.

Four other readers skipped blocks listed by name and now treat both forms the same:

- `blockFunction` from `better-supabase/sql` returns the function's name instead of `undefined`, so doctor's check for drifted open invoice items runs.
- Doctor BS353 reports conversion and relation links that no installed block records.
- Doctor BS427 reports a `gen.functions.<name>.notNull` entry the block already declares.
- `gen` types the results a block declares as never null without `| null`, for example those of `dispatch_webhook`.
