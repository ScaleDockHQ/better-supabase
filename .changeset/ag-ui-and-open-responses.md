---
"better-supabase": minor
---

Serve the assistant to AG-UI front ends and OpenAI-style clients. `createAgUiHandler` and `createResponsesHandler` from the new `better-supabase/ai-sdk/protocols` run the same assistant as the chat route, with the same model checks, quota, budget, storage and usage. The user and the tenant come from the verified session, and the run stops when the client leaves. `assistant.start()` runs an answer without the HTTP layer, for another protocol.
