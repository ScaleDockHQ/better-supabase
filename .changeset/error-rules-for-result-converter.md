---
"better-supabase": minor
---

`defineBetterResultErrors` takes `{ rules }` as a fourth argument. Each rule has a `when` test and a `to` error class, runs before the kind classes, and adds its class to the converter's error type, so a state conflict or an upper-case business-rule hint can map to its own error.
