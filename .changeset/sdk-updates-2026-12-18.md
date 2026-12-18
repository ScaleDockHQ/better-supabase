---
"better-supabase": minor
---

Move the SDK peers to their newest releases past the release-age window.

| Peer                                                      | Range          |
| --------------------------------------------------------- | -------------- |
| `ai`                                                      | `>=7.1.10 <8`  |
| `@ai-sdk/react`                                           | `>=4.0.206 <5` |
| `@ai-sdk/mcp`                                             | `>=2.0.117 <3` |
| `@ai-sdk/workflow`                                        | `>=2.0.132 <3` |
| `@ai-sdk/sandbox-vercel`                                  | `>=1.0.214 <2` |
| `chat`, `@chat-adapter/catalog`, `@chat-adapter/whatsapp` | `>=4.49.0 <5`  |
| `eve`                                                     | `>=1.16.0 <2`  |
| `@vercel/schedules`                                       | `>=0.1.0 <0.2` |
| `@supabase/supabase-js`                                   | `^2.120.1`     |

- Durable workflow chats send source parts to the client again:
  `@ai-sdk/workflow` 2.0.123 turned `sendSources` off by default.
- The `@supabase/postgrest-js` dependency floor is `^2.120.1`, where
  `maxAffected()` and `rollback()` replace a conflicting client `Prefer` key.
- eve stays at 1.16: 1.17 and later run Workflow spec 11, which the Supabase
  World on `@workflow/world` 5.4 does not support yet.
