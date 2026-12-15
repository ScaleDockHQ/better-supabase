---
"better-supabase": minor
---

The `chat-sdk-state` block takes `storage: "state-pg"`, which lays out its tables like `@chat-adapter/state-pg` so either adapter reads the other's rows, and `tables.installations: null` leaves out the install registry for a bot that serves one workspace.
