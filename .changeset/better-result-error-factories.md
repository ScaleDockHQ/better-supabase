---
"better-supabase": minor
---

`defineBetterResultErrors` takes a factory `({ message, error }) => error` wherever it took an error class: for a kind, for the fallback and for a rule's `to`. Error classes whose constructor takes another shape, such as `(message, code)`, now fit, and the converter's error type is the factories' return types. Rules of different classes or factories now add each one to the error type. The new types are `DbErrorFactory`, `DbErrorInput` and `DbErrorTarget`.
