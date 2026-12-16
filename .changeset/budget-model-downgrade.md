---
"better-supabase": minor
---

`createGatewayBudget({ tiers: [{ atBps: 8000, model }] })` moves an organization to a cheaper model when it used a share of its AI budget. `check` then takes the call's `model` and returns the model to use, with a `downgrade` when it changed. `governedGatewayOptions` takes that decision, tags the call `downgraded-from:<model>` and drops its fallbacks to other models, and `genAiTelemetry` sets `better_supabase.ai.downgraded_from` on the span. `createAssistant` takes the budget as `budget`, and `assistantMetadata` sends `downgradedFrom` to the client.
