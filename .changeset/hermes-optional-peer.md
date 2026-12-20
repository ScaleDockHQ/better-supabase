---
"better-supabase": patch
---

Resolve the internal `#optional-peer` loader to a static fallback under the `react-native` condition so Hermes bytecode compilation succeeds when an Expo app imports entries that reach optional peer loaders.
