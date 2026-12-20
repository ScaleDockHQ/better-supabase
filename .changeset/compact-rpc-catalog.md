---
"better-supabase": patch
---

`gen` writes smaller lazy RPC metadata for large schemas and points custom output names at the correct TypeScript declaration. Repeated `$rpc` calls no longer scan the function list, and a failed metadata import can retry on the next call.
