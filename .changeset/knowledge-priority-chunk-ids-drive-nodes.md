---
"better-supabase": minor
---

The knowledge block takes three SQL options, off by default. `priorityDirection: "asc"` ranks a collection with a lower priority first. `chunkIds: "uuid"` gives each chunk a uuid that search returns as the chunk id, over the block's own chunks table or a mapped `id` column. `driveNodes: true` lets a document name the drive node it was made from through `driveNodeId`.
