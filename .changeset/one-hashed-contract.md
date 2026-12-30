---
"better-supabase": minor
---

`gen` writes the server's schema as one `contract.json` with a content hash, and `contractSchema(contract)` builds the schema from it. It replaces `generated.meta.js` and `generated.functions.js`; run `better-supabase gen` to rewrite the files, your imports stay the same. `schema.meta.contract` holds the hashes at runtime.

**Breaking:** `gen.serverTables` is removed, because the server loads the whole contract at start. A direct import of `generated.meta.js` or `generated.functions.js` no longer resolves; read `schema.meta` and `schema.meta.functions`.

`better-supabase contract emit` writes the contract from your migrations or schema files without a database, `contract show` prints its hashes and `contract diff` names the objects that differ between two contracts. Set `database.source.sql: true` to make `gen` read the SQL files too.
