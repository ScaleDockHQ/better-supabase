---
"better-supabase": minor
---

`createSupabaseState` implements Chat SDK 4.49's `setMax`, which cancellation scopes need. The `chat-sdk-state` SQL module goes to version 3 and adds `chat_state_set_max`, which keeps the greater number under a key and refreshes its TTL. Run `better-supabase upgrade`, then generate the migration. `testChatState` checks `setMax` when the state implements it.
