---
"better-supabase": minor
---

`createAgentRuntime({ compact: { summarize } })` summarizes a long agent run with the AI SDK 7.1 compaction helpers. Once a model call's input reaches `maxInputTokens` (read with `tokenUsage`), `splitMessages` keeps the system messages and the recent exchanges, and the older messages become one `createSummaryMessage`. `compactMessages` from `better-supabase/ai-sdk/agents` does the same to a stored history.
