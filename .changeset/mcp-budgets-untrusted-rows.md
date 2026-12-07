---
"better-supabase": minor
---

Breaking: `supabaseMcpHandler` and `supabaseMcp()` turn on only the `database`, `debugging` and `docs` feature groups when `features` is unset (`DEFAULT_SUPABASE_MCP_FEATURES`), which lists 1,100 to 3,754 tokens of tools instead of Supabase's 8,565. Generated `<table>_list` tools take a `listBudget` of at most 100 rows and 32,768 bytes by default, and say in `truncated` when a page was cut, and every table tool result marks its rows as untrusted data in the text content while `structuredContent` stays plain. The docs say that `supabaseMcpHandler` serves MCP 2026-07-28 clients only, and that `projectRef` does not confine the branch tools when `readOnly` is false.
