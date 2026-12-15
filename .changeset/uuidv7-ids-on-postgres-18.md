---
"better-supabase": minor
---

Set `database.sql.postgresMajor` to `18` to give block tables `uuidv7()` ids, which sort by creation time. Without it, ids stay `gen_random_uuid()`.
