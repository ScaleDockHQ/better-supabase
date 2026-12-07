---
"better-supabase": minor
---

Snapshots now get their stable ids from `@supabase/postgrest-typegen`'s `stabilizeGeneratorMetadata`, which hashes each object's name, so every id in `supabase/snapshot.json` changes the next time you run `better-supabase gen --save-snapshot`. A snapshot saved by an earlier release still reads and generates the same files. Snapshots now keep `rpcFunctions`, resolved before the ids are hashed, which adds about 11% to their size, and `gen --metadata` exits 65 for a document that refers to an object it does not contain.
