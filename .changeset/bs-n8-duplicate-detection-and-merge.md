---
"better-supabase": minor
---

Add the `duplicates` block, which finds records of one type that look like the same thing, queues each pair as a candidate you can dismiss, and merges one record into the other with its references moved to the survivor, an audit record and a redirect from the merged id.
