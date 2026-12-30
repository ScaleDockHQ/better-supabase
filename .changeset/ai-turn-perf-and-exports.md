---
"better-supabase": minor
---

Speed up AI chat and durable workflow turns and export gateway, message stability, and turn-settings helpers:

- Overlap `chats.get` with `models.allowed` and `summarizedHistory` with `options.tools` in `createAssistant`, wire `promptCache.markers` onto `args.tools` and `args.promptCache`, and apply `settleInterruptedToolCalls` and `withStableToolInputs` during history conversion.
- Cache `authorizeModel` checks once per model id in `createAgentRuntime` (while still checking models swapped in by `prepareStep`).
- Add `record_ai_tool_approvals` in `ai-chat` SQL module version 12 (`approvals.requestAll`) so `aiChatTurnStore` records multiple waiting tool calls in one database round trip with automatic fallback on version 11 schemas.
- Export `readStreamFromCursor`, `collectExtrasFromParts`, and `collectStreamSnapshot`, support `extras`, `parts`, and `streams.cursors` on `settleTurn` and `aiChatTurnStore.save`, support `alreadyClaimed` on `claimTurn`, `durableTurn`, and `durableChat`, and let `durableTurn` accept a custom `TurnStore`.
- Export `toGatewayInferenceRegion`, `speed`, `allowFallbackFromFast`, and standalone `sessionId` on `gatewayOptions`, plus `settleInterruptedToolCalls`, `withStableToolInputs`, and `agentTurnSettings`.
