---
"better-supabase": patch
---

`better-supabase doctor` on TypeScript 7.1 no longer slows down with every file it checks or stops with an `EBADF` error on a large project. The symbol tier now keeps one TypeScript snapshot for the whole run instead of opening a new one for each lookup. If the TypeScript process exits during a run, the doctor matches the remaining reads by receiver name and says why.
