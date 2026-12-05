---
"better-supabase": patch
---

`useAction`, `useImage`, `useUpload` and the sign-in hooks now compile under the React Compiler, which skipped them before, so apps with `reactCompiler: true` memoize them. The hooks that read their latest options from an effect use `useEffectEvent`.
