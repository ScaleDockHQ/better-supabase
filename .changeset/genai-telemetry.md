---
"better-supabase": minor
---

`genAiTelemetry()` from `better-supabase/otel` is an AI SDK telemetry integration that emits the OpenTelemetry GenAI spans and metrics of release 0.1.0: `invoke_agent`, `chat`, `embeddings` and `execute_tool`, with token counters, the tenant and the chat. `traceRetrieval(knowledge)` adds a `retrieval` span to each search, and `traceAgentRun()` wraps a run of another runtime. Prompts, answers and tool arguments stay out unless you set `captureContent` to `"redacted"` or `"full"`; file bytes stay out either way. Register it instead of `@ai-sdk/otel`, not next to it.
