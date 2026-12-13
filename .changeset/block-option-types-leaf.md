---
"better-supabase": patch
---

Type checking an app that imports `better-supabase` no longer loads the ai-chat and usage clients or four block SQL builders: their option types moved to small files of their own. A program that reads one table checks 519 library files instead of 777, with about 58% fewer types. Every type keeps its export path.
