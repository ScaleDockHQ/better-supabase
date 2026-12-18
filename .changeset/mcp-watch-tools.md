---
"better-supabase": minor
---

`connectTools` takes `onNotification`, which receives every JSON-RPC notification the server sends. Its result has `watch()`, which opens an MCP 2026-07-28 `subscriptions/listen` subscription: when the server's tool list changes, the new fingerprint goes to the connectors block and the connected tools reject with `CONNECTOR_TOOLS_CHANGED` until you connect again. `watch` also passes on prompt and resource notifications when you ask for them.

Breaking: `ConnectedTools` has a required `watch` method, so a hand-written implementation of the interface needs one.
