---
"better-supabase": minor
---

`gen` reads only the migration statements that can change audit registrations or install `vector`, scans each SQL text once, and keeps the reader's facts in `node_modules/.cache/better-supabase/facts/files.json`, so a `gen` that changes nothing on a project with 53 MB of SQL takes 3 seconds of CPU and about 1 GB of memory instead of 17 to 20 seconds and 2.2 to 2.4 GB. Each run also removes the retired `parse` and `parsed-ok` cache folders and all but the three newest catalog snapshots. A SQL file with a NUL byte now fails to read instead of losing the statements after it, and a parse error on a line with non-ASCII text points at the right column.
