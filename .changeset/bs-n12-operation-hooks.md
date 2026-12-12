---
"better-supabase": minor
---

Block operations with several steps now expose named hooks with compensation (ADR 1382). `orders.checkout` takes `operationHooks` for `cartPriced`, `orderPlaced` and `paymentCreated`, plus an `additionalData` schema for extra values the caller passes along. A handler gets a copy of its step's data and can't change it. When a handler returns a `DbError` or throws, the checkout rolls back: the order it placed is cancelled and every compensation registered so far runs in reverse order. Build your own operations with `startOperation` and `defineOperationHooks` from `better-supabase/blocks`, and check a hook set with `testOperationHooks` from `better-supabase/testing`.
